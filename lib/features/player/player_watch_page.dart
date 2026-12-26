import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/frosted_surface.dart';
import '../detail/episode_filter.dart';
import '../../l10n/l10n.dart';
import 'episode_loading_card.dart';
import 'episode_player_route.dart';
import 'in_app_mini_player.dart';
import 'seek_preview.dart';
import 'watch_page_info.dart';
import 'watch_page_motion.dart';
import 'wavy_seekbar.dart';

/// Portrait watch page: the stable video surface on top, episode info below.
///
/// Owns NO playback decisions. Everything arrives as immutable data plus
/// callbacks; position ticks rebuild only the seek row, never the info below.
class PlayerWatchPage extends StatefulWidget {
  const PlayerWatchPage({
    super.key,
    required this.video,
    this.skipOverlay,
    this.nextUpOverlay,
    this.edgeToEdge = false,
    required this.header,
    this.coverHeaders,
    this.loading = false,
    this.loadingStatus,
    this.bufferingStream,
    this.initialBuffering = false,
    this.firstFrameStream,
    this.initialFirstFrame = 0,
    this.ambientFrameStream,
    this.ambientEnabled = true,
    this.wavySeekbar = false,
    required this.positionStream,
    this.bufferStream,
    required this.durationStream,
    required this.playingStream,
    required this.initialPlaying,
    required this.initialPosition,
    required this.initialDuration,
    required this.hasPrevious,
    this.nextThumb,
    this.nextLabel,
    this.nextTitle,
    required this.autoplay,
    required this.episodes,
    this.seasons,
    this.selectedSeason,
    this.onSelectSeason,
    this.serverName,
    this.coverUrl,
    required this.onTogglePlay,
    required this.onSeek,
    this.loadingOverlay,
    this.loadingCard,
    this.previewSource,
    this.onSeekBy,
    this.doubleTapSeconds = 10,
    this.onHoldSpeedChanged,
    required this.onPrevious,
    required this.onNext,
    required this.onFullscreen,
    this.onMinimize,
    this.startMinimized = false,
    this.minimizeRequests,
    required this.onBack,
    required this.onServer,
    required this.onAudio,
    required this.onSubtitles,
    required this.onMore,
    required this.onOpenEpisode,
    this.onSetWatched,
    this.onPlayMirror,
    this.downloadButton,
    this.isEpisodeWatched,
    required this.onComments,
    this.loadCommentPreview,
    this.commentsRev = 0,
    required this.onAutoplayChanged,
    this.isMovie = false,
  });

  /// Uses movie wording while retaining the playable rows and their actions.
  final bool isMovie;

  /// The one video surface, built by the parent. This page only sizes it.
  final Widget video;
  final Widget Function(bool controlsVisible)? skipOverlay;

  /// The Up Next pill, bottom-left over the video (null or empty most of the time).
  final Widget Function(bool controlsVisible)? nextUpOverlay;
  final bool edgeToEdge;
  final WatchPageHeader header;
  final Map<String, String>? coverHeaders;

  /// A resolve is in flight (episode switch or first load). The page stays —
  /// the spinner sits on the mini player instead of a black loader screen.
  final bool loading;
  final String? loadingStatus;
  final Stream<bool>? bufferingStream;
  final bool initialBuffering;

  /// First-frame signal (player width; null = latch off). While no frame has
  /// decoded, the startup artwork takes the place of transport controls.
  final Stream<int?>? firstFrameStream;
  final int initialFirstFrame;

  /// Live video frame for the ambient glow (see [_ambientBackdrop]). Null
  /// stream = still art only.
  final Stream<Uint8List?>? ambientFrameStream;

  /// Off hides the glow entirely (also skips the cover-art sample below) —
  /// the "Ambient player screen" setting.
  final bool ambientEnabled;
  final bool wavySeekbar;
  final Stream<Duration> positionStream;
  final Stream<Duration>? bufferStream;
  final Stream<Duration?> durationStream;
  final Stream<bool> playingStream;
  final bool initialPlaying;

  /// Last known values at handoff. The streams below don't replay, so without
  /// these a layout switch reads 00:00 until the next tick — or forever when
  /// paused.
  final Duration initialPosition;
  final Duration initialDuration;

  final bool hasPrevious;
  final String? nextThumb;
  final String? nextLabel;
  final String? nextTitle;
  final bool autoplay;
  final List<WatchPageEpisode> episodes;

  /// Season chips above the list (detail-screen parity). Null/<=1 season
  /// hides the row; tapping filters the list in place, identity intact.
  final List<int>? seasons;
  final int? selectedSeason;
  final ValueChanged<int?>? onSelectSeason;

  final String? serverName;
  final String? coverUrl;

  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeek;

  /// Startup loader (backdrop, logo, status) drawn over the video until its
  /// first frame lands.
  final Widget? loadingOverlay;

  /// While this covers the video, the buttons in the middle stay out of its way.
  final EpisodeCardRun? loadingCard;

  /// Where scrub-preview frames come from; null when this source can't be
  /// previewed (TV, iOS, no url).
  final ({String uri, Map<String, String>? headers, bool local})? Function()?
  previewSource;
  final ValueChanged<Duration>? onSeekBy;
  final int doubleTapSeconds;
  final ValueChanged<bool>? onHoldSpeedChanged;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onFullscreen;
  final VoidCallback? onMinimize;

  /// Opens already sitting in the mini player's spot and animates to full
  /// size, as when the mini player is tapped open.
  final bool startMinimized;

  /// Notifies when something outside (system back) wants the page to
  /// minimize with the same morph as the back chevron.
  final Listenable? minimizeRequests;
  final VoidCallback onBack;
  final VoidCallback onServer;
  final VoidCallback onAudio;
  final VoidCallback onSubtitles;
  final VoidCallback onMore;
  final ValueChanged<int> onOpenEpisode;
  final void Function(int, bool)? onSetWatched;
  final ValueChanged<int>? onPlayMirror;
  final Widget Function(WatchPageEpisode)? downloadButton;
  final bool Function(int)? isEpisodeWatched;

  /// Null for the user's own files, which have none.
  final VoidCallback? onComments;

  /// Top comment of the playing episode for the card, or null for none.
  final Future<({String name, String text, int count, String? photo})?>
  Function()?
  loadCommentPreview;

  /// Changes when the thread may have changed (the comments sheet closed).
  final int commentsRev;
  final ValueChanged<bool> onAutoplayChanged;

  @override
  State<PlayerWatchPage> createState() => _PlayerWatchPageState();
}

enum _WatchEpisodeAction { reverse, autoplay }

enum _WatchRowAction { watched, mirror }

class _PlayerWatchPageState extends State<PlayerWatchPage>
    with SingleTickerProviderStateMixin {
  bool _controlsVisible = true;
  bool _expanded = false;
  Timer? _videoTapTimer;
  Offset _videoSwipeStart = Offset.zero;
  final _rotationPull = ValueNotifier(0.0);

  /// 0 = full watch page, 1 = sitting in the mini player's spot. The finger
  /// drives it while pulling down; a spring finishes or reverses the move.
  final _minimize = ValueNotifier(0.0);
  late final AnimationController _settle;
  Rect _videoRect = Rect.zero;
  Rect _dockRect = Rect.zero;
  bool _minimizing = false;
  Rect? _restoreFrom;
  Timer? _videoSeekTimer;
  Timer? _videoFeedbackTimer;
  int _lastVideoTapSide = 0;
  int _pendingVideoSeek = 0;
  int _videoSeekSide = 0;
  int _videoSeekSeconds = 0;
  bool _showAfterVideoTap = false;
  bool _holdingSpeed = false;
  ValueChanged<bool>? _heldSpeedCallback;
  late bool _playing = widget.initialPlaying;
  StreamSubscription<bool>? _playingSub;
  Timer? _hideTimer;

  // Held locally while the finger is down, so the thumb follows it instead of
  // snapping back to the 4Hz sampled position (that was the lag), and so we
  // seek once on release rather than flooding mpv on every move.
  double? _dragMs;
  SeekPreview? _preview;

  void _startPreview() {
    final src = widget.previewSource?.call();
    if (src == null) return;
    if (_preview?.uri != src.uri) {
      _preview?.dispose();
      _preview = SeekPreview(
        uri: src.uri,
        headers: src.headers,
        local: src.local,
      );
    }
  }

  late final ScrollController _scroll;
  final ValueNotifier<double> _ambientOpacity = ValueNotifier(1);

  // House pattern (see PlayerSeekBar): the raw position stream fires ~once
  // per decoded frame, so a StreamBuilder on it rebuilds 60×/s. Sample to
  // ~4Hz — invisible for a creeping thumb, and scrubbing stays smooth
  // because it runs off the finger via onSeek, not this stream.
  // ponytail: same 250ms bucket the fixed seekbar uses, no new machinery.
  late final Stream<Duration> _sampledPosition = widget.positionStream
      .map((p) => Duration(milliseconds: (p.inMilliseconds ~/ 250) * 250))
      .distinct()
      // Broadcast: the subtree can remount (miniplayer switches) and re-listen.
      .asBroadcastStream();

  /// Row keys by real episode index, so scroll-to-current and jump land
  /// on the right row in list and grid alike.
  final Map<int, GlobalKey> _rowKeys = {};
  GlobalKey _rowKey(int index) => _rowKeys.putIfAbsent(index, GlobalKey.new);
  String _lastFingerprint = '';

  /// Display state (season comes from the parent): range page, reversed
  /// order, grid vs list. All presentational — tapped rows always carry the
  /// real episode index, so playback never sees this.
  int _range = 0;
  bool _reversed = false;
  bool _grid = false;

  late bool _frameUp;
  StreamSubscription<int?>? _frameSub;
  StreamSubscription<Uint8List?>? _ambientSub;

  /// The wash colors sampled from the latest frame (or cover).
  Color _glowTop = Colors.black;
  Color _glowBottom = Colors.black;

  /// Bumps per accepted frame so the crossfade always has a new key.
  int _glowRev = 0;

  @override
  void initState() {
    super.initState();
    widget.loadingCard?.addListener(_cardChanged);
    _settle = AnimationController.unbounded(vsync: this)
      ..addListener(() => _minimize.value = _settle.value.clamp(0.0, 1.0));
    widget.minimizeRequests?.addListener(_minimizeByTap);
    if (widget.startMinimized) {
      _restoreFrom = lastDockedRect;
      _minimize.value = 1;
      _minimizing = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _finishMinimize(0);
      });
    }
    _scroll = ScrollController()..addListener(_fadeAmbient);
    _frameUp = widget.firstFrameStream == null || widget.initialFirstFrame > 0;
    _frameSub = widget.firstFrameStream?.listen((w) {
      if (!mounted || _frameUp || (w ?? 0) <= 0) return;
      setState(() => _frameUp = true);
    });
    if (widget.ambientEnabled) {
      _ambientSub = widget.ambientFrameStream?.listen((bytes) {
        if (!mounted || bytes == null || bytes.isEmpty) return;
        unawaited(_applyAmbientBytes(bytes));
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToCurrent();
      if (widget.ambientEnabled) {
        _sampledCover = null;
        unawaited(_sampleCoverArt());
      }
    });
    _playingSub = widget.playingStream.listen((p) {
      if (!mounted || p == _playing) return;
      setState(() => _playing = p);
      if (p) {
        _armHide();
      } else {
        _hideTimer?.cancel();
        setState(() => _controlsVisible = true);
      }
    });
    _armHide();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToCurrent());
  }

  @override
  void dispose() {
    widget.loadingCard?.removeListener(_cardChanged);
    _cancelVideoGestures();
    _hideTimer?.cancel();
    _playingSub?.cancel();
    _frameSub?.cancel();
    _ambientSub?.cancel();
    _preview?.dispose();
    _scroll.dispose();
    _ambientOpacity.dispose();
    _rotationPull.dispose();
    widget.minimizeRequests?.removeListener(_minimizeByTap);
    _settle.dispose();
    _minimize.dispose();
    super.dispose();
  }

  String? _sampledCover;

  /// Decodes one grab tiny and keeps its mood color. Decoding small keeps
  /// this cheap; a corrupt read never swaps the glow out.
  Future<void> _applyAmbientBytes(Uint8List bytes) async {
    final c = await decodeAmbientGlowColor(bytes);
    if (c == null || !mounted) return;
    // A near-black grab on top of an existing glow adds nothing — a
    // paused black frame must not paint the wash away.
    final lum = ambientLuminance(c.top) + ambientLuminance(c.bottom);
    if (lum < 28 && _glowRev > 0) return;
    setState(() {
      _glowTop = c.top;
      _glowBottom = c.bottom;
      _glowRev++;
    });
  }

  /// Seeds the wash from the cover art so the page glows before (or without)
  /// any live frame. Runs once per cover; live frames always win afterwards.
  Future<void> _sampleCoverArt() async {
    final cover = (widget.coverUrl ?? '').trim();
    if (cover.isEmpty || !mounted || _sampledCover == cover) return;
    _sampledCover = cover;
    final revAtRequest = _glowRev;
    try {
      final client = HttpClient();
      try {
        final req = await client.getUrl(Uri.parse(cover));
        widget.coverHeaders?.forEach(req.headers.set);
        final resp = await req.close().timeout(const Duration(seconds: 8));
        if (resp.statusCode != HttpStatus.ok) return;
        final bytes = await resp
            .fold<BytesBuilder>(BytesBuilder(), (b, d) => b..add(d))
            .then((b) => b.takeBytes());
        if (!mounted || widget.coverUrl != cover || _glowRev != revAtRequest) {
          return;
        }
        await _applyAmbientBytes(bytes);
      } finally {
        client.close();
      }
    } catch (_) {
      // Offline cover, bad headers — the page stays on plain black.
    }
  }

  void _fadeAmbient() {
    _ambientOpacity.value = (1 - _scroll.offset / 180).clamp(0.0, 1.0);
  }

  /// Display order after the reverse toggle.
  List<WatchPageEpisode> get _ordered =>
      _reversed ? widget.episodes.reversed.toList() : widget.episodes;

  int get _rangeCount => episodeRangeCount(_ordered.length);

  /// Visible page: the current range slice of the display order.
  List<WatchPageEpisode> get _paged {
    final d = _ordered;
    if (d.length <= kEpisodeRangeChunk) return d;
    final s = episodeRangeSlice(_range.clamp(0, _rangeCount - 1), d.length);
    return d.sublist(s.start, s.end);
  }

  String _rangeLabel(int i) {
    final s = episodeRangeSlice(i, _ordered.length);
    return '${s.start + 1}\u2013${s.end}';
  }

  String _fingerprint(List<WatchPageEpisode> eps) =>
      '${eps.length}:${eps.isEmpty ? -1 : eps.first.index}'
      ':${eps.isEmpty ? -1 : eps.last.index}';

  int? _revealedIndex;
  int _revealRequest = 0;

  /// Materialize the target within its page before scrolling it into view.
  void _revealEp(int realIndex, {bool force = false}) {
    if (!force && _revealedIndex == realIndex) return;
    final at = _ordered.indexWhere((e) => e.index == realIndex);
    if (at < 0) return;
    final want = at ~/ kEpisodeRangeChunk;
    if (want != _range) setState(() => _range = want);
    _revealedIndex = realIndex;
    final request = ++_revealRequest;
    void seek(int step) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || request != _revealRequest || !_scroll.hasClients) {
          return;
        }
        final ctx = _rowKey(realIndex).currentContext;
        if (ctx != null) {
          unawaited(
            Scrollable.ensureVisible(
              ctx,
              duration: const Duration(milliseconds: 250),
              alignment: 0.3,
            ),
          );
          return;
        }
        if (step > _paged.length + 1) return;
        final position = _scroll.position;
        final next = step == 0
            ? 0.0
            : (position.pixels + position.viewportDimension * 0.75).clamp(
                0.0,
                position.maxScrollExtent,
              );
        if (step > 0 && next == position.pixels) return;
        _scroll.jumpTo(next);
        seek(step + 1);
        WidgetsBinding.instance.scheduleFrame();
      });
    }

    seek(0);
  }

  void _scrollToCurrent() {
    final cur = _ordered.where((e) => e.current);
    if (cur.isEmpty) return;
    _revealEp(cur.first.index);
  }

  void _cardChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(PlayerWatchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!oldWidget.loading && widget.loading) ||
        oldWidget.header.title != widget.header.title ||
        oldWidget.header.subtitle != widget.header.subtitle ||
        (oldWidget.onHoldSpeedChanged != null &&
            widget.onHoldSpeedChanged == null)) {
      _cancelVideoGestures();
    }
    if (_fingerprint(widget.episodes) != _lastFingerprint) {
      _lastFingerprint = _fingerprint(widget.episodes);
      _revealedIndex = null;
      _revealRequest++;
    }
    _scrollToCurrent();
    if (widget.coverUrl != oldWidget.coverUrl) {
      _sampledCover = null;
      unawaited(_sampleCoverArt());
    }
  }

  /// Glass style: the card shows back/forward 10 s like the landscape dock,
  /// instead of the episode arrows.
  bool get _glassSeek =>
      sl.isRegistered<PlaybackPrefs>() &&
      sl<PlaybackPrefs>().playerUiStyle == PlaybackPrefs.playerUiGlassDock;

  void _seekTen(int seconds) {
    widget.onSeekBy?.call(Duration(seconds: seconds));
    _armHide();
  }

  void _armHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && _playing) setState(() => _controlsVisible = false);
    });
  }

  void _poke() {
    if (_controlsVisible) {
      _hideTimer?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      setState(() => _controlsVisible = true);
      if (_playing) _armHide();
    }
  }

  void _flushVideoSeek() {
    _videoSeekTimer?.cancel();
    final seconds = _pendingVideoSeek;
    _pendingVideoSeek = 0;
    if (mounted && !widget.loading && seconds != 0) {
      widget.onSeekBy?.call(Duration(seconds: seconds));
    }
  }

  void _tapVideo(TapUpDetails details, double width) {
    if (widget.onSeekBy == null || widget.loading || !_frameUp) {
      _poke();
      return;
    }
    final side = details.localPosition.dx < width / 3
        ? -1
        : details.localPosition.dx > width * 2 / 3
        ? 1
        : 0;
    final repeated =
        side != 0 &&
        _lastVideoTapSide == side &&
        (_videoTapTimer?.isActive ?? false);
    _videoTapTimer?.cancel();
    _lastVideoTapSide = side;
    if (side == 0) {
      _showAfterVideoTap = false;
      _poke();
      return;
    }
    if (repeated) {
      _showAfterVideoTap = false;
      if (_videoSeekSide != side) {
        _flushVideoSeek();
        _videoSeekSeconds = 0;
      }
      _videoSeekSide = side;
      _videoSeekSeconds += widget.doubleTapSeconds;
      _pendingVideoSeek += side * widget.doubleTapSeconds;
      _videoSeekTimer?.cancel();
      _videoSeekTimer = Timer(
        const Duration(milliseconds: 350),
        _flushVideoSeek,
      );
      _videoFeedbackTimer?.cancel();
      _videoFeedbackTimer = Timer(const Duration(milliseconds: 800), () {
        if (mounted) {
          setState(() {
            _videoSeekSide = 0;
            _videoSeekSeconds = 0;
          });
        }
      });
      setState(() {});
    } else {
      _showAfterVideoTap = !_controlsVisible;
      if (_controlsVisible) _poke();
    }
    _videoTapTimer = Timer(const Duration(milliseconds: 280), () {
      _lastVideoTapSide = 0;
      if (mounted && _showAfterVideoTap && !_controlsVisible) _poke();
      _showAfterVideoTap = false;
    });
  }

  void _startSpeedHold() {
    if (widget.loading || !_frameUp || widget.onHoldSpeedChanged == null) {
      return;
    }
    _videoTapTimer?.cancel();
    _lastVideoTapSide = 0;
    _showAfterVideoTap = false;
    _heldSpeedCallback = widget.onHoldSpeedChanged;
    _heldSpeedCallback!(true);
    setState(() => _holdingSpeed = true);
  }

  void _endSpeedHold({bool rebuild = true}) {
    if (!_holdingSpeed) return;
    _holdingSpeed = false;
    _heldSpeedCallback?.call(false);
    _heldSpeedCallback = null;
    if (rebuild && mounted) setState(() {});
  }

  void _cancelVideoGestures() {
    _videoTapTimer?.cancel();
    _videoSeekTimer?.cancel();
    _videoFeedbackTimer?.cancel();
    _lastVideoTapSide = 0;
    _pendingVideoSeek = 0;
    _videoSeekSide = 0;
    _videoSeekSeconds = 0;
    _showAfterVideoTap = false;
    _endSpeedHold(rebuild: false);
  }

  Widget _videoGestureLabel(String text, {bool speed = false}) => DecoratedBox(
    decoration: BoxDecoration(
      color: speed ? Colors.black.withValues(alpha: 0.5) : Colors.black54,
      borderRadius: BorderRadius.circular(speed ? 13 : 14),
    ),
    child: Padding(
      padding: speed
          ? const EdgeInsets.fromLTRB(10, 6, 12, 6)
          : const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (speed) ...[
            const Icon(
              Icons.fast_forward_rounded,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 5),
          ],
          Text(
            text,
            style: AppText.caption.copyWith(
              color: Colors.white,
              fontWeight: FontWeight.w600,
              fontSize: speed ? 13.5 : null,
              height: speed ? 1.1 : null,
              letterSpacing: speed ? 0.3 : null,
            ),
          ),
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final padding = MediaQuery.paddingOf(context);
    final sideInset = widget.edgeToEdge ? 0.0 : 12.0;
    final w = size.width - padding.horizontal - 2 * sideInset;
    final videoH = (w * 9 / 16).clamp(0.0, size.height * 0.38);
    _videoRect = Rect.fromLTWH(
      padding.left + sideInset,
      padding.top + 4,
      w,
      videoH,
    );
    _dockRect =
        _restoreFrom ??
        defaultDockRect(
          size,
          padding,
          rtl: Directionality.of(context) == TextDirection.rtl,
          keyboard: MediaQuery.viewInsetsOf(context).bottom,
        );
    return ValueListenableBuilder<double>(
      valueListenable: _minimize,
      child: _info(),
      builder: (context, p, info) => Scaffold(
        backgroundColor: Colors.transparent,
        body: Stack(
          children: [
            // The page's black fades away so the screen underneath shows.
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(color: Colors.black.withValues(alpha: 1 - p)),
              ),
            ),
            // Everything but the video fades out and slides away first.
            Opacity(
              opacity: (1 - p * 3).clamp(0.0, 1.0),
              child: Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: padding.top + videoH + 4,
                    child: Stack(children: [_ambientBackdrop()]),
                  ),
                  SafeArea(
                    bottom: false,
                    child: Column(
                      children: [
                        SizedBox(height: videoH + 4),
                        Expanded(
                          child: IgnorePointer(
                            ignoring: p > 0,
                            child: Transform.translate(
                              offset: Offset(0, p * 80),
                              child: info,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SafeArea(
              bottom: false,
              child: Align(
                alignment: Alignment.topLeft,
                child: _morphing(
                  p,
                  padding,
                  sideInset,
                  _video(videoH, sideInset),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Moves the video card along a straight line to the mini player's spot,
  /// shrinking as it goes. [p] is the 0..1 progress of that move.
  Widget _morphing(
    double p,
    EdgeInsets padding,
    double sideInset,
    Widget child,
  ) {
    // Always wrapped (identity at 0) so the video never remounts mid-drag.
    final scale = ui.lerpDouble(1, _dockRect.width / _videoRect.width, p)!;
    final at = Offset.lerp(_videoRect.topLeft, _dockRect.topLeft, p)!;
    // The box scales about its own top-left; the card sits (sideInset, 4)
    // inside it.
    final box = Offset(padding.left, padding.top);
    final shift = at - (box + Offset(sideInset, 4) * scale);
    return Transform.translate(
      offset: shift,
      child: Transform.scale(
        scale: scale,
        alignment: Alignment.topLeft,
        child: child,
      ),
    );
  }

  // ── Video ────────────────────────────────────────────────────────────────

  /// Both glows fade with scrolling; the lower one ends below Comments.
  Widget _ambientBackdrop({bool belowVideo = false}) {
    if (!widget.ambientEnabled || _glowRev <= 0) return const SizedBox.shrink();
    return Positioned.fill(
      child: IgnorePointer(
        child: ValueListenableBuilder<double>(
          valueListenable: _ambientOpacity,
          builder: (context, opacity, child) => Opacity(
            key: ValueKey(
              belowVideo ? 'ambient-info-opacity' : 'ambient-video-opacity',
            ),
            opacity: opacity,
            child: child,
          ),
          child: RepaintBoundary(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 900),
              child: SizedBox.expand(
                key: ValueKey<int>(_glowRev),
                child: DecoratedBox(
                  key: ValueKey(belowVideo ? 'ambient-info' : 'ambient-video'),
                  decoration: BoxDecoration(
                    gradient: belowVideo
                        ? LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            stops: const [0, 0.35, 1],
                            colors: [
                              _glowBottom.withValues(alpha: 0.65),
                              _glowBottom.withValues(alpha: 0.35),
                              _glowBottom.withValues(alpha: 0),
                            ],
                          )
                        : RadialGradient(
                            center: Alignment.bottomCenter,
                            radius: 1.4,
                            colors: [
                              _glowBottom.withValues(alpha: 0.65),
                              _glowTop.withValues(alpha: 0.25),
                            ],
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Transparent scrims keep the controls legible on bright frames.
  Widget _video(double h, double sideInset) => GestureDetector(
    dragStartBehavior: DragStartBehavior.down,
    onVerticalDragStart: (details) {
      _videoTapTimer?.cancel();
      _videoSwipeStart = details.globalPosition;
      // Grabbing the card mid-spring hands control back to the finger.
      if (_minimizing) _settle.stop();
    },
    onVerticalDragUpdate: (details) {
      final movement = _videoSwipeStart - details.globalPosition;
      final vertical = movement.dy.abs() > movement.dx.abs();
      final down = vertical && movement.dy < 0 && widget.onMinimize != null;
      _rotationPull.value = vertical && movement.dy > 0 ? -movement.dy : 0;
      if (down) {
        _setMinimizing(true);
        _minimize.value = (-movement.dy / _minimizeTravel).clamp(0.0, 1.0);
      } else if (_minimizing) {
        _minimize.value = 0;
      }
    },
    onVerticalDragCancel: () {
      _rotationPull.value = 0;
      if (_minimizing) _finishMinimize(0);
    },
    onVerticalDragEnd: (details) {
      final movement = _videoSwipeStart - details.globalPosition;
      _rotationPull.value = 0;
      final vertical = movement.dy.abs() > movement.dx.abs();
      final velocity = details.primaryVelocity ?? 0;
      if (_minimizing) {
        // Past a quarter of the way, or flicked down, it finishes; flicking
        // back up cancels even a long pull.
        final commit =
            velocity > 800 || (velocity > -800 && _minimize.value >= .25);
        _finishMinimize(commit ? velocity : velocity, commit: commit);
        return;
      }
      if (movement.dy.abs() < watchPageRotationSwipeDistance || !vertical) {
        return;
      }
      if (movement.dy > 0) widget.onFullscreen();
    },
    child: WatchPageRotationPreview(
      pull: _rotationPull,
      child: _videoCard(h, sideInset),
    ),
  );

  double get _minimizeTravel => math.max(1.0, _dockRect.top - _videoRect.top);

  /// Lets the screen underneath show while the card is away from the top.
  void _setMinimizing(bool value) {
    if (_minimizing == value) return;
    _minimizing = value;
    final route = ModalRoute.of(context);
    if (route is EpisodePlayerRoute) route.setSeeThrough(value);
  }

  /// Springs the morph to the mini player ([commit]) or back to full size.
  void _finishMinimize(double velocity, {bool commit = false}) {
    final from = _minimize.value;
    final target = commit ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _minimize.value = target;
      _settled(commit);
      return;
    }
    _settle.value = from;
    _settle
        .animateWith(
          SpringSimulation(
            SpringDescription.withDampingRatio(
              mass: 1,
              stiffness: 320,
              ratio: 1,
            ),
            from,
            target,
            velocity / _minimizeTravel,
          ),
        )
        .whenComplete(() {
          if (mounted) _settled(commit);
        });
  }

  void _settled(bool commit) {
    if (commit) {
      widget.onMinimize?.call();
      // If the host refused (nothing to dock), return to the full page.
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _minimize.value = 0;
        _setMinimizing(false);
      }
    } else {
      _minimize.value = 0;
      _restoreFrom = null;
      _setMinimizing(false);
    }
  }

  /// Back chevron: the same morph, without a finger.
  void _minimizeByTap() {
    // Only a move that is actually running blocks this; a stale flag must not.
    if (_settle.isAnimating || widget.onMinimize == null) return;
    _setMinimizing(true);
    _finishMinimize(0, commit: true);
  }

  Widget _videoCard(double h, double sideInset) {
    return Padding(
      // SafeArea already clears the status bar — no double inset.
      padding: EdgeInsets.fromLTRB(sideInset, 4, sideInset, 0),
      child: ClipRRect(
        borderRadius: widget.edgeToEdge
            ? BorderRadius.zero
            : BorderRadius.circular(18),
        child: SizedBox(
          key: const ValueKey('watch-video'),
          height: h,
          width: double.infinity,
          child: Stack(
            fit: StackFit.expand,
            children: [
              widget.video,
              if (!_frameUp && widget.loadingOverlay != null)
                Positioned.fill(child: widget.loadingOverlay!),
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: 64,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x59000000), Color(0x00000000)],
                      ),
                    ),
                  ),
                ),
              ),
              const Positioned(
                bottom: 0,
                left: 0,
                right: 0,
                height: 110,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.bottomCenter,
                        end: Alignment.topCenter,
                        colors: [Color(0x8C000000), Color(0x00000000)],
                      ),
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                child: LayoutBuilder(
                  builder: (context, constraints) => GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onTapUp: (details) =>
                        _tapVideo(details, constraints.maxWidth),
                    onLongPressStart: widget.onHoldSpeedChanged == null
                        ? null
                        : (_) => _startSpeedHold(),
                    onLongPressEnd: widget.onHoldSpeedChanged == null
                        ? null
                        : (_) => _endSpeedHold(),
                    onLongPressCancel: widget.onHoldSpeedChanged == null
                        ? null
                        : () => _endSpeedHold(),
                  ),
                ),
              ),
              Positioned.fill(
                key: const ValueKey('watch-seek-feedback'),
                child: IgnorePointer(
                  child: _videoSeekSide == 0
                      ? const SizedBox.shrink()
                      : Align(
                          alignment: Alignment(
                            _videoSeekSide < 0 ? -.65 : .65,
                            0,
                          ),
                          child: _videoGestureLabel(
                            '${_videoSeekSide < 0 ? '−' : '+'}${_videoSeekSeconds}s',
                          ),
                        ),
                ),
              ),
              Positioned(
                key: const ValueKey('watch-speed-feedback'),
                top: 12,
                left: 0,
                right: 0,
                child: IgnorePointer(
                  child: _holdingSpeed
                      ? Center(child: _videoGestureLabel('2×', speed: true))
                      : const SizedBox.shrink(),
                ),
              ),
              Positioned(
                top: 6,
                left: 6,
                child: AnimatedOpacity(
                  opacity: _controlsVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: WatchPlayerButton(
                      key: const ValueKey('watch-back'),
                      icon: Icons.arrow_back_ios_new_rounded,
                      label: context.l10n.back,
                      size: 32,
                      iconSize: 18,
                      onTap: widget.onMinimize != null
                          ? _minimizeByTap
                          : widget.onBack,
                    ),
                  ),
                ),
              ),
              Positioned.fill(
                bottom: 60,
                child: StreamBuilder<bool>(
                  stream: widget.bufferingStream,
                  initialData: widget.initialBuffering,
                  builder: (context, snapshot) {
                    if (!_frameUp || (widget.loadingCard?.up ?? false)) {
                      return const SizedBox.shrink();
                    }
                    final busy = widget.loading || snapshot.data == true;
                    return AnimatedOpacity(
                      opacity: _controlsVisible || busy ? 1 : 0,
                      duration: const Duration(milliseconds: 200),
                      child: IgnorePointer(
                        ignoring: !_controlsVisible && !busy,
                        child: Align(
                          alignment: const Alignment(0, 0.5),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Visibility(
                                visible: _controlsVisible,
                                maintainState: true,
                                maintainAnimation: true,
                                maintainSize: true,
                                child: WatchPlayerButton(
                                  icon: _glassSeek
                                      ? Icons.replay_10_rounded
                                      : Icons.skip_previous_rounded,
                                  label: _glassSeek
                                      ? context.l10n.rewind10Seconds
                                      : context.l10n.previousEpisode,
                                  size: 44,
                                  iconSize: 24,
                                  onTap: _glassSeek
                                      ? () => _seekTen(-10)
                                      : widget.hasPrevious
                                      ? widget.onPrevious
                                      : null,
                                ),
                              ),
                              const SizedBox(width: 16),
                              WatchPlayerButton(
                                key: const ValueKey('watch-play'),
                                icon: _playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                label: busy
                                    ? context.l10n.loading
                                    : (_playing
                                          ? context.l10n.pause
                                          : context.l10n.play),
                                size: 56,
                                iconSize: 32,
                                busy: busy,
                                onTap: busy
                                    ? null
                                    : () {
                                        widget.onTogglePlay();
                                        _armHide();
                                      },
                              ),
                              const SizedBox(width: 16),
                              Visibility(
                                visible: _controlsVisible,
                                maintainState: true,
                                maintainAnimation: true,
                                maintainSize: true,
                                child: WatchPlayerButton(
                                  icon: _glassSeek
                                      ? Icons.forward_10_rounded
                                      : Icons.skip_next_rounded,
                                  label: _glassSeek
                                      ? context.l10n.forward10Seconds
                                      : context.l10n.nextEpisode,
                                  size: 44,
                                  iconSize: 24,
                                  onTap: _glassSeek
                                      ? () => _seekTen(10)
                                      : widget.nextTitle != null
                                      ? widget.onNext
                                      : null,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              if (widget.loadingStatus != null)
                Positioned(
                  top: 12,
                  left: 50,
                  right: 50,
                  child: IgnorePointer(
                    child: Text(
                      widget.loadingStatus!,
                      textAlign: TextAlign.center,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: Colors.white,
                        shadows: const [
                          Shadow(blurRadius: 6, color: Colors.black),
                        ],
                      ),
                    ),
                  ),
                ),
              if (widget.skipOverlay case final overlay?)
                PositionedDirectional(
                  end: 12,
                  bottom: 48,
                  child: overlay(_controlsVisible),
                ),
              if (widget.nextUpOverlay case final overlay?)
                PositionedDirectional(
                  start: 12,
                  bottom: _controlsVisible ? 56 : 12,
                  child: overlay(_controlsVisible),
                ),
              Positioned(left: 0, right: 0, bottom: 0, child: _seekRow()),
            ],
          ),
        ),
      ),
    );
  }

  /// Seek row rebuilds at ~4Hz off the sampled position (not per frame).
  Widget _seekRow() {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: AnimatedOpacity(
        opacity: _controlsVisible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(
          ignoring: !_controlsVisible,
          child: StreamBuilder<Duration?>(
            stream: widget.durationStream,
            initialData: widget.initialDuration,
            builder: (context, durSnap) {
              final total = durSnap.data ?? Duration.zero;
              return StreamBuilder<Duration>(
                stream: _sampledPosition,
                initialData: widget.initialPosition,
                builder: (context, posSnap) {
                  final pos = posSnap.data ?? Duration.zero;
                  final maxMs = total.inMilliseconds > 0
                      ? total.inMilliseconds.toDouble()
                      : 1.0;
                  final value = (_dragMs ?? pos.inMilliseconds.toDouble())
                      .clamp(0.0, maxMs);
                  final shown = Duration(milliseconds: value.round());
                  void onStart(double v) {
                    _startPreview();
                    setState(() => _dragMs = v);
                    _preview?.request(Duration(milliseconds: v.round()));
                  }

                  void onChange(double v) {
                    setState(() => _dragMs = v);
                    _preview?.request(Duration(milliseconds: v.round()));
                  }

                  void onEnd(double v) {
                    widget.onSeek(Duration(milliseconds: v.round()));
                    setState(() => _dragMs = null);
                  }

                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            if (widget.wavySeekbar)
                              StreamBuilder<Duration>(
                                stream: widget.bufferStream,
                                initialData: Duration.zero,
                                builder: (context, bufSnap) {
                                  final bufMs = (bufSnap.data ?? Duration.zero)
                                      .inMilliseconds;
                                  final bufferedFrac = total.inMilliseconds > 0
                                      ? (bufMs / total.inMilliseconds).clamp(
                                          0.0,
                                          1.0,
                                        )
                                      : 0.0;
                                  return WavySeekbar(
                                    min: 0,
                                    max: maxMs,
                                    value: value,
                                    buffered: bufferedFrac,
                                    primaryColor: resolveWavyPrimaryColor(
                                      context,
                                    ),
                                    isPlaying: _playing,
                                    hudVisible: _controlsVisible,
                                    isScrubbing: _dragMs != null,
                                    height: 24.0,
                                    onChangeStart: onStart,
                                    onChanged: onChange,
                                    onChangeEnd: onEnd,
                                  );
                                },
                              )
                            else
                              SizedBox(
                                height: 24,
                                child: SliderTheme(
                                  data: SliderTheme.of(context).copyWith(
                                    activeTrackColor: AppColors.accent,
                                    inactiveTrackColor: Colors.white.withValues(
                                      alpha: 0.35,
                                    ),
                                    thumbColor: AppColors.accent,
                                    thumbShape: const RoundSliderThumbShape(
                                      enabledThumbRadius: 5,
                                    ),
                                    overlayShape: const RoundSliderOverlayShape(
                                      overlayRadius: 10,
                                    ),
                                    trackHeight: 3,
                                    trackShape:
                                        const RectangularSliderTrackShape(),
                                  ),
                                  child: Slider(
                                    padding: EdgeInsets.zero,
                                    value: value,
                                    max: maxMs,
                                    onChangeStart: onStart,
                                    onChanged: onChange,
                                    onChangeEnd: onEnd,
                                  ),
                                ),
                              ),
                            if (_dragMs != null)
                              Positioned(
                                left:
                                    ((value / maxMs) *
                                                (MediaQuery.sizeOf(
                                                      context,
                                                    ).width -
                                                    32) -
                                            84)
                                        .clamp(
                                          0.0,
                                          MediaQuery.sizeOf(context).width -
                                              32 -
                                              168,
                                        ),
                                bottom: 30,
                                width: 168,
                                child: _ScrubBubble(
                                  preview: _preview,
                                  time: formatWatchTime(shown),
                                ),
                              ),
                          ],
                        ),
                        SizedBox(
                          height: 32,
                          child: Row(
                            children: [
                              Text(
                                '${formatWatchTime(shown)} / ${formatWatchTime(total)}',
                                style: AppText.caption.copyWith(
                                  color: Colors.white,
                                  fontSize: 13,
                                ),
                              ),
                              const Spacer(),
                              IconButton(
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints.tightFor(
                                  width: 32,
                                  height: 32,
                                ),
                                icon: const Icon(
                                  Icons.fullscreen_rounded,
                                  color: Colors.white,
                                  size: 24,
                                ),
                                onPressed: () {
                                  _flushVideoSeek();
                                  widget.onFullscreen();
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  // ── Info ─────────────────────────────────────────────────────────────────

  bool get _titleShown => _frameUp || widget.loadingOverlay == null;

  Widget _info() {
    final l10n = context.l10n;
    // CustomScrollView + SliverList: a 1000-episode title only builds the
    // rows on screen instead of inflating every thumbnail up front (that
    // eager Column is what froze One Piece on entry).
    return WatchPageChange(
      value: _grid,
      move: false,
      child: CustomScrollView(
        controller: _scroll,
        slivers: [
          SliverToBoxAdapter(
            child: Stack(
              children: [
                _ambientBackdrop(belowVideo: true),
                Padding(
                  padding: const EdgeInsets.only(top: 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AnimatedOpacity(
                        // Episode name stays hidden behind the startup loader
                        // (space is kept so nothing jumps when it appears).
                        opacity: _titleShown ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: WatchPageChange(
                            value: widget.header.title,
                            child: Text(
                              widget.header.title,
                              style: AppText.headline.copyWith(
                                color: Colors.white,
                                fontSize: 20,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                      if (widget.header.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        AnimatedOpacity(
                          opacity: _titleShown ? 1 : 0,
                          duration: const Duration(milliseconds: 250),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: WatchPageChange(
                              value: widget.header.subtitle,
                              child: Text(
                                widget.header.subtitle,
                                style: AppText.caption.copyWith(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      _actionRow(l10n),
                      if (widget.header.description != null) ...[
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: _descriptionCard(),
                        ),
                      ],
                      if (widget.onComments != null) ...[
                        const SizedBox(height: 12),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                          child: _commentsRow(l10n),
                        ),
                      ],
                      const SizedBox(height: 16),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (widget.episodes.isNotEmpty)
            SliverToBoxAdapter(child: _episodesHeader(l10n)),
          if (_paged.isNotEmpty)
            _grid && !(widget.isMovie && widget.episodes.length == 1)
                ? SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    sliver: SliverGrid.builder(
                      gridDelegate:
                          const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 8,
                            crossAxisSpacing: 8,
                            childAspectRatio: 16 / 10,
                          ),
                      itemCount: _paged.length,
                      itemBuilder: (context, i) => _episodeTile(_paged[i]),
                    ),
                  )
                : SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                    sliver: SliverList.builder(
                      itemCount: _paged.length,
                      itemBuilder: (context, i) => _episodeRow(_paged[i]),
                    ),
                  ),
        ],
      ),
    );
  }

  Widget _actionRow(AppLocalizations l10n) {
    final serverLabel = widget.serverName?.trim().isNotEmpty ?? false
        ? 'Server · ${widget.serverName!.trim().split(RegExp(r"[\r\n]")).first}'
        : l10n.watchServer;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
      child: Row(
        children: [
          _chip(Icons.dns_outlined, serverLabel, widget.onServer),
          _chip(Icons.headphones_outlined, l10n.audio, widget.onAudio),
          _chip(Icons.subtitles_outlined, l10n.subtitles, widget.onSubtitles),
          _chip(Icons.more_horiz_rounded, l10n.more, widget.onMore),
        ],
      ),
    );
  }

  Widget _chip(IconData icon, String label, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 8),
      child: WatchPagePress(
        child: GestureDetector(
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: AppColors.surface2,
              borderRadius: BorderRadius.circular(999),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width * 0.58,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, color: Colors.white, size: 18),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.body.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _descriptionCard() {
    final l10n = context.l10n;
    return FrostedSurface(
      blur: false,
      borderRadius: BorderRadius.circular(20),
      child: AnimatedSize(
        duration: watchPageMotionEnabled(context)
            ? const Duration(milliseconds: 220)
            : Duration.zero,
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              WatchPageChange(
                value: widget.header.description,
                child: Text(
                  widget.header.description!,
                  style: AppText.body.copyWith(color: AppColors.textSecondary),
                  maxLines: _expanded ? null : 3,
                  overflow: _expanded ? null : TextOverflow.ellipsis,
                ),
              ),
              GestureDetector(
                onTap: () => setState(() => _expanded = !_expanded),
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _expanded ? l10n.watchSeeLess : l10n.watchSeeMore,
                    style: AppText.body.copyWith(
                      color: AppColors.accent,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _commentsRow(AppLocalizations l10n) {
    return GestureDetector(
      onTap: widget.onComments,
      child: FrostedSurface(
        blur: false,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
          child: _CommentsCardBody(
            title: l10n.watchComments,
            load: widget.loadCommentPreview,
            refreshKey: Object.hash(widget.header.subtitle, widget.commentsRev),
          ),
        ),
      ),
    );
  }

  /// The episode list header, mirroring the detail screen: a season
  /// dropdown pill on the left, jump / reverse / grid actions on the right,
  /// and a horizontal 1-50 style range row below for long titles. The
  /// scrolling rows below ARE the up-next and the picker.
  Widget _episodesHeader(AppLocalizations l10n) {
    final multiSeason = widget.seasons != null && widget.seasons!.length > 1;
    final showRanges = _ordered.length > kEpisodeRangeChunk;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(
                widget.isMovie
                    ? l10n.movie
                    : '${l10n.watchEpisodes} (${widget.episodes.length})',
                style: AppText.body.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const Spacer(),
              if (!widget.isMovie) ...[
                _roundBtn(
                  Icons.search_rounded,
                  l10n.findEpisode,
                  () => _openJumpDialog(l10n),
                ),
                const SizedBox(width: 8),
              ],
              if (!widget.isMovie || widget.episodes.length > 1) ...[
                _roundBtn(
                  _grid ? Icons.view_list_rounded : Icons.grid_view_rounded,
                  _grid ? l10n.listView : l10n.gridView,
                  () => setState(() => _grid = !_grid),
                ),
                const SizedBox(width: 8),
              ],
              _moreMenu(l10n),
            ],
          ),
          if (multiSeason || showRanges)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                children: [
                  if (multiSeason) _seasonPill(l10n),
                  if (multiSeason && showRanges) const SizedBox(width: 8),
                  if (showRanges)
                    Expanded(
                      child: SizedBox(
                        height: 32,
                        child: ListView.separated(
                          key: const ValueKey('watch_ranges'),
                          scrollDirection: Axis.horizontal,
                          padding: EdgeInsets.zero,
                          clipBehavior: Clip.none,
                          itemCount: _rangeCount,
                          separatorBuilder: (_, _) => const SizedBox(width: 8),
                          itemBuilder: (context, i) {
                            final sel = i == _range.clamp(0, _rangeCount - 1);
                            return Material(
                              animationDuration: watchPageMotionEnabled(context)
                                  ? const Duration(milliseconds: 180)
                                  : Duration.zero,
                              color: sel
                                  ? AppColors.accent
                                  : AppColors.surface2,
                              borderRadius: BorderRadius.circular(999),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () => setState(() {
                                  _revealRequest++;
                                  _range = i;
                                }),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                  ),
                                  child: Center(
                                    child: Text(
                                      _rangeLabel(i),
                                      style: AppText.caption.copyWith(
                                        color: sel
                                            ? Colors.white
                                            : AppColors.textSecondary,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// Round action button, same shape language as the detail header.
  Widget _roundBtn(IconData icon, String semantic, VoidCallback onTap) {
    return Semantics(
      button: true,
      label: semantic,
      child: Material(
        color: AppColors.surface2,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, color: AppColors.textPrimary, size: 20),
          ),
        ),
      ),
    );
  }

  Widget _moreMenu(AppLocalizations l10n) {
    return PopupMenuButton<_WatchEpisodeAction>(
      tooltip: l10n.more,
      icon: const Icon(Icons.more_vert_rounded, size: 20),
      padding: EdgeInsets.zero,
      style: IconButton.styleFrom(
        backgroundColor: AppColors.surface2,
        fixedSize: const Size.square(36),
        minimumSize: const Size.square(36),
        maximumSize: const Size.square(36),
        padding: EdgeInsets.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: const CircleBorder(),
      ),
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      onSelected: (action) {
        if (action == _WatchEpisodeAction.autoplay) {
          widget.onAutoplayChanged(!widget.autoplay);
          return;
        }
        setState(() {
          _reversed = !_reversed;
          _range = 0;
          _scrollToCurrent();
        });
      },
      itemBuilder: (_) => [
        _episodeMenuItem(
          _WatchEpisodeAction.reverse,
          Icons.swap_vert_rounded,
          l10n.watchReverseOrder,
          _reversed,
        ),
        _episodeMenuItem(
          _WatchEpisodeAction.autoplay,
          Icons.play_circle_outline_rounded,
          l10n.watchAutoplay,
          widget.autoplay,
        ),
      ],
    );
  }

  PopupMenuItem<_WatchEpisodeAction> _episodeMenuItem(
    _WatchEpisodeAction action,
    IconData icon,
    String label,
    bool checked,
  ) => PopupMenuItem(
    value: action,
    child: Row(
      children: [
        Icon(icon, size: 20),
        const SizedBox(width: 12),
        Expanded(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 12),
        SizedBox(
          width: 20,
          height: 20,
          child: checked ? const Icon(Icons.check_rounded, size: 18) : null,
        ),
      ],
    ),
  );

  /// Season dropdown pill. Opens the same kind of bottom sheet the detail
  /// screen uses; picking filters the inline list in place.
  Widget _seasonPill(AppLocalizations l10n) {
    final selected = widget.selectedSeason ?? widget.seasons!.first;
    final label = '${l10n.season} $selected';
    return Material(
      color: AppColors.surface2,
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _openSeasonSheet(l10n),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              WatchPageChange(
                value: label,
                child: Text(label, style: AppText.headline),
              ),
              const SizedBox(width: 6),
              const Icon(
                Icons.keyboard_arrow_down_rounded,
                color: AppColors.textPrimary,
                size: 22,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openSeasonSheet(AppLocalizations l10n) async {
    final seasons = widget.seasons ?? const <int>[];
    final picked = await showModalBottomSheet<int?>(
      context: context,
      backgroundColor: AppColors.surface,
      barrierColor: Colors.black54,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      sheetAnimationStyle: watchPageMotionEnabled(context)
          ? const AnimationStyle(
              duration: Duration(milliseconds: 200),
              reverseDuration: Duration(milliseconds: 180),
            )
          : (MediaQuery.disableAnimationsOf(context)
                ? AnimationStyle.noAnimation
                : null),
      builder: (ctx) => WatchPageMenuEntrance(
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
                child: Text(l10n.season, style: AppText.title),
              ),
              const Divider(height: 1, color: AppColors.hairline),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.of(ctx).size.height * 0.6,
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.only(bottom: 12),
                    children: [
                      for (final s in seasons)
                        _seasonSheetRow(
                          ctx,
                          label: '${l10n.season} $s',
                          selected: widget.selectedSeason == s,
                          onTap: () => Navigator.pop(ctx, s),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (picked != widget.selectedSeason ||
        (picked == null && widget.selectedSeason != null)) {
      widget.onSelectSeason?.call(picked);
    }
  }

  Widget _seasonSheetRow(
    BuildContext ctx, {
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
        child: Row(
          children: [
            Expanded(
              child: Text(
                label,
                style: AppText.body.copyWith(
                  color: selected ? AppColors.accent : AppColors.textPrimary,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
            if (selected) Icon(Icons.check_rounded, color: AppColors.accent),
          ],
        ),
      ),
    );
  }

  /// Jump to an episode number: switches to its range page, then scrolls
  /// the row into view. Unknown numbers dismiss quietly.
  Future<void> _openJumpDialog(AppLocalizations l10n) async {
    final controller = TextEditingController();
    final go = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.jumpToEpisode),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: InputDecoration(hintText: l10n.episodeNumber),
          onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v.trim())),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(l10n.cancel),
          ),
          TextButton(
            onPressed: () =>
                Navigator.pop(ctx, int.tryParse(controller.text.trim())),
            child: Text(l10n.go),
          ),
        ],
      ),
    );
    if (go == null || !mounted) return;
    final at = widget.episodes.indexWhere((e) => e.number?.toInt() == go);
    final target = at >= 0 ? at : go - 1;
    if (target < 0 || target >= widget.episodes.length) return;
    _revealEp(widget.episodes[target].index, force: true);
  }

  Future<void> _episodeMenu(WatchPageEpisode ep) async {
    final watched = widget.isEpisodeWatched?.call(ep.index) ?? ep.watched;
    final action = await showModalBottomSheet<_WatchRowAction>(
      context: context,
      backgroundColor: AppColors.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => WatchPageMenuEntrance(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                child: Text(
                  ep.heading,
                  style: AppText.headline,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (widget.onSetWatched != null)
                ListTile(
                  leading: Icon(
                    watched
                        ? Icons.remove_done_rounded
                        : Icons.check_circle_outline_rounded,
                  ),
                  title: Text(
                    watched ? 'Mark as unwatched' : 'Mark as watched',
                  ),
                  onTap: () => Navigator.pop(ctx, _WatchRowAction.watched),
                ),
              if (widget.onPlayMirror != null &&
                  (ep.unavailableReason ?? '').trim().isEmpty)
                ListTile(
                  leading: const Icon(Icons.swap_horiz_rounded),
                  title: Text(context.l10n.playMirror),
                  onTap: () => Navigator.pop(ctx, _WatchRowAction.mirror),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (action == _WatchRowAction.watched) {
      widget.onSetWatched?.call(ep.index, !watched);
    }
    if (action == _WatchRowAction.mirror) widget.onPlayMirror?.call(ep.index);
  }

  Widget _episodeRow(WatchPageEpisode ep) {
    final reason = (ep.unavailableReason ?? '').trim();
    final dead = reason.isNotEmpty;
    // Detail-screen row, unchanged: no card, no dividers — whitespace only.
    // The heading glows for the playing episode; dead rows dim with the
    // catalogue's own reason in the meta line.
    final row = Padding(
      padding: const EdgeInsets.fromLTRB(0, 10, 0, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(10),
                child: SizedBox(
                  width: 116,
                  height: 65,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ep.thumb.isEmpty
                          ? Container(color: AppColors.surface2)
                          : CachedNetworkImage(
                              imageUrl: ep.thumb,
                              httpHeaders: widget.coverHeaders,
                              fit: BoxFit.cover,
                              memCacheWidth: 320,
                              errorWidget: (_, _, _) =>
                                  Container(color: AppColors.surface2),
                            ),
                      if (ep.watched && !ep.current)
                        const Align(
                          alignment: Alignment.bottomRight,
                          child: Padding(
                            padding: EdgeInsets.all(4),
                            child: Icon(
                              Icons.check_circle_rounded,
                              color: Colors.white,
                              size: 20,
                            ),
                          ),
                        ),
                      if (ep.current)
                        const Center(
                          child: Icon(
                            Icons.play_circle_filled_rounded,
                            color: Colors.white,
                            size: 28,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedDefaultTextStyle(
                      duration: watchPageMotionEnabled(context)
                          ? const Duration(milliseconds: 180)
                          : Duration.zero,
                      style: AppText.body.copyWith(
                        color: dead
                            ? AppColors.textTertiary
                            : ep.current
                            ? AppColors.accent
                            : ep.watched
                            ? AppColors.textSecondary
                            : Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                      child: Text(
                        ep.heading,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (ep.meta.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          ep.meta,
                          style: AppText.caption.copyWith(
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
              if (!dead && widget.downloadButton != null) ...[
                const SizedBox(width: 8),
                widget.downloadButton!(ep),
              ],
            ],
          ),
          if (ep.synopsis.isNotEmpty && !dead)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                ep.synopsis,
                style: AppText.caption.copyWith(
                  color: AppColors.textSecondary,
                  fontStyle: FontStyle.italic,
                  height: 1.4,
                ),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ),
    );
    final interactive = Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: _rowKey(ep.index),
        onTap: dead ? null : () => widget.onOpenEpisode(ep.index),
        onLongPress: widget.onSetWatched == null && widget.onPlayMirror == null
            ? null
            : () => _episodeMenu(ep),
        splashColor: AppColors.accentSoft,
        highlightColor: AppColors.surface,
        child: row,
      ),
    );
    return dead ? Opacity(opacity: .55, child: interactive) : interactive;
  }

  Widget _episodeTile(WatchPageEpisode ep) {
    final reason = (ep.unavailableReason ?? '').trim();
    final dead = reason.isNotEmpty;
    final label = ep.number != null
        ? '${ep.number!.toInt()}'
        : '${ep.index + 1}';
    final tile = AnimatedContainer(
      key: _rowKey(ep.index),
      duration: watchPageMotionEnabled(context)
          ? const Duration(milliseconds: 180)
          : Duration.zero,
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: ep.current
            ? AppColors.accent.withValues(alpha: 0.16)
            : AppColors.surface2,
        borderRadius: BorderRadius.circular(12),
        border: ep.current ? Border.all(color: AppColors.accent) : null,
      ),
      alignment: Alignment.center,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          splashColor: AppColors.accentSoft,
          highlightColor: AppColors.surface,
          onTap: dead ? null : () => widget.onOpenEpisode(ep.index),
          onLongPress:
              widget.onSetWatched == null && widget.onPlayMirror == null
              ? null
              : () => _episodeMenu(ep),
          child: Center(
            child: Text(
              label,
              style: AppText.headline.copyWith(
                color: dead
                    ? AppColors.textTertiary
                    : ep.current
                    ? AppColors.accent
                    : ep.watched
                    ? AppColors.textSecondary
                    : Colors.white,
              ),
            ),
          ),
        ),
      ),
    );
    return dead ? Opacity(opacity: .55, child: tile) : tile;
  }
}

/// Shared portrait control so resolving and playing use the same chrome.
class WatchPlayerButton extends StatelessWidget {
  const WatchPlayerButton({
    super.key,
    required this.icon,
    required this.label,
    required this.size,
    required this.iconSize,
    required this.onTap,
    this.busy = false,
  });

  final IconData icon;
  final String label;
  final double size;
  final double iconSize;
  final VoidCallback? onTap;
  final bool busy;

  /// Glass style pref; the shared pref box may not exist in widget tests.
  bool get _glass =>
      sl.isRegistered<PlaybackPrefs>() &&
      sl<PlaybackPrefs>().playerUiStyle == PlaybackPrefs.playerUiGlassDock;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: label,
      button: !busy,
      enabled: onTap != null && !busy,
      child: Material(
        color: Colors.transparent,
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: AbsorbPointer(
          absorbing: busy,
          child: InkWell(
            onTap: busy ? null : onTap,
            child: SizedBox.square(
              dimension: size < 48 ? 48 : size,
              child: Center(
                child: Container(
                  width: size,
                  height: size,
                  decoration: _glass
                      ? BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Color(0x4D24262E), Color(0x6614161C)],
                          ),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.35),
                            width: 1.2,
                          ),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x2E000000),
                              blurRadius: 8,
                              offset: Offset(0, 2),
                            ),
                          ],
                        )
                      : BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.5),
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                  child: Center(
                    child: busy
                        ? const SizedBox.square(
                            dimension: 24,
                            child: CircularProgressIndicator(
                              color: Colors.white,
                              strokeWidth: 2.5,
                            ),
                          )
                        : Icon(
                            icon,
                            size: iconSize,
                            color: onTap != null
                                ? Colors.white
                                : Colors.white30,
                          ),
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

/// Thumbnail + time shown above the thumb while scrubbing in portrait.
class _ScrubBubble extends StatelessWidget {
  const _ScrubBubble({required this.preview, required this.time});
  final SeekPreview? preview;
  final String time;

  @override
  Widget build(BuildContext context) {
    final p = preview;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (p != null)
          ValueListenableBuilder<Uint8List?>(
            valueListenable: p.frame,
            builder: (context, bytes, _) => Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 168,
                  height: 94,
                  color: Colors.black,
                  child: bytes == null
                      ? const SizedBox.shrink()
                      : Image.memory(
                          bytes,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        ),
                ),
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.8),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            child: Text(
              time,
              style: AppText.caption.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Title row (title, light count, "View all" chip) with the top comment's
/// avatar and first two lines under it. The preview stays empty when there is
/// nothing to show (signed out, offline).
class _CommentsCardBody extends StatefulWidget {
  const _CommentsCardBody({
    required this.title,
    required this.load,
    required this.refreshKey,
  });
  final String title;
  final Future<({String name, String text, int count, String? photo})?>
  Function()?
  load;
  final Object? refreshKey;

  @override
  State<_CommentsCardBody> createState() => _CommentsCardBodyState();
}

class _CommentsCardBodyState extends State<_CommentsCardBody> {
  ({String name, String text, int count, String? photo})? _item;
  int _ask = 0;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void didUpdateWidget(_CommentsCardBody old) {
    super.didUpdateWidget(old);
    if (old.refreshKey != widget.refreshKey) _fetch();
  }

  Future<void> _fetch() async {
    final load = widget.load;
    final ask = ++_ask;
    if (load == null) return;
    ({String name, String text, int count, String? photo})? got;
    try {
      got = await load();
    } catch (_) {}
    if (mounted && ask == _ask) setState(() => _item = got);
  }

  @override
  Widget build(BuildContext context) {
    final it = _item;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(
              widget.title,
              style: AppText.body.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (it != null && it.count > 0) ...[
              const SizedBox(width: 6),
              Text(
                '${it.count}',
                style: TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 12,
                  fontWeight: FontWeight.w300,
                ),
              ),
            ],
            const Spacer(),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
              decoration: BoxDecoration(
                color: AppColors.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                'View all',
                style: TextStyle(
                  color: AppColors.accent,
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        if (it != null) _preview(it),
      ],
    );
  }

  Widget _preview(({String name, String text, int count, String? photo}) it) {
    final style = AppText.body.copyWith(
      color: AppColors.textSecondary,
      fontSize: 13,
    );
    if (it.name.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Text(it.text, style: style),
      );
    }
    final hue = (it.name.hashCode & 0x7fffffff) % 360;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          CircleAvatar(
            radius: 13,
            foregroundImage: (it.photo ?? '').startsWith('https://')
                ? NetworkImage(it.photo!)
                : null,
            onForegroundImageError: (_, _) {},
            backgroundColor: HSVColor.fromAHSV(
              1,
              hue.toDouble(),
              .55,
              .55,
            ).toColor(),
            child: Text(
              it.name.characters.first.toUpperCase(),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 12,
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              it.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: style,
            ),
          ),
        ],
      ),
    );
  }
}
