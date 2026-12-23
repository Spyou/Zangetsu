import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../core/models/episode.dart';
import '../../core/models/episode_title.dart';
import '../../core/ui/performance_prefs.dart';
import '../../l10n/l10n.dart';
import '../detail/cubit/detail_cubit.dart' show seasonOf;

const _black = Color(0xFF0A0A0B);
const _ink = Color(0xFFF4F2EA);
const _soft = Color(0xFFC9C5BA);
const _dim = Color(0xFFAAA69B);
const _red = Color(0xFFE0182A);

double _part(int t, int start, int end) =>
    ((t - start) / (end - start)).clamp(0.0, 1.0);
double _ease(double x) => 1 - (1 - x) * (1 - x) * (1 - x);

/// 7.0 is "7", 12.5 stays "12.5".
String? episodeCardNumber(double? value) =>
    value == null || value < 0 || !value.isFinite
    ? null
    : value == value.truncateToDouble()
    ? '${value.toInt()}'
    : '$value';

/// What the card says. A film, a live channel or an episode without a number
/// shows only its name.
class EpisodeCardInfo {
  const EpisodeCardInfo({
    this.number,
    this.show = '',
    this.name = '',
    this.meta = '',
  });

  factory EpisodeCardInfo.of(
    BuildContext context, {
    required String show,
    required bool isMovie,
    Episode? episode,
  }) => EpisodeCardInfo.from(
    context.l10n,
    show: show,
    isMovie: isMovie,
    episode: episode,
  );

  factory EpisodeCardInfo.from(
    AppLocalizations l10n, {
    required String show,
    required bool isMovie,
    Episode? episode,
  }) {
    if (isMovie || episode == null) {
      return EpisodeCardInfo(show: show, name: show);
    }
    final number = episodeCardNumber(episode.number);
    final season = seasonOf(episode);
    return EpisodeCardInfo(
      number: number,
      show: show,
      name: episodeCardName(episode) ?? show,
      meta: [
        if (season != null) l10n.seasonNumber(season),
        if (number != null) l10n.playerCardEpisode(number),
      ].join(' · '),
    );
  }

  final String? number;
  final String show;
  final String name;
  final String meta;
}

/// One loading of one episode. The player screen owns it, so the card carries
/// on where it was when it is rebuilt somewhere else (portrait, full screen).
/// Time only passes while a card is on screen.
class EpisodeCardRun extends ChangeNotifier {
  /// A video ready sooner than this goes straight on screen, with no card.
  static const holdMs = 400;
  static const leaveMs = 200;

  bool _active = false;
  int _ms = 0;
  int _leftAt = -1;
  String? _from;
  bool _solid = true;

  bool get active => _active;

  /// The card itself is showing, not just waiting to see if it is needed.
  bool get up => _active && _ms >= holdMs;

  /// Covers the screen at once when [solid] (nothing has played yet). Otherwise
  /// the old picture stays until the hold is over, and [from] rolls over to the
  /// new number. Without [hold] it shows straight away.
  void begin({String? from, bool solid = true, bool hold = true}) {
    final already = up || !hold;
    _active = true;
    _from = from;
    _solid = solid || already;
    _ms = already ? holdMs : 0;
    _leftAt = -1;
    notifyListeners();
  }

  /// How long it has been showing, so the native player's card can carry on.
  int? get shownMs => up ? _ms - holdMs : null;

  /// The picture is on screen.
  void leave() {
    if (!_active || _leftAt >= 0) return;
    if (up) {
      _leftAt = _ms;
    } else {
      _active = false;
    }
    notifyListeners();
  }

  void dismiss() {
    if (!_active) return;
    _active = false;
    notifyListeners();
  }

  void advance(int ms) {
    final before = up;
    _ms += ms;
    if (up != before) notifyListeners();
    if (_leftAt >= 0 && _ms - _leftAt >= leaveMs) dismiss();
  }
}

/// The loading card: big episode number painted in like ink, a thin red cut,
/// the names, and what is being waited for. Same design as the Android players'
/// EpisodeCardView.
class EpisodeLoadingCard extends StatefulWidget {
  const EpisodeLoadingCard({
    super.key,
    required this.run,
    required this.info,
    required this.status,
    this.artwork,
    this.speed,
    this.dimmed = false,
    this.progress = 0,
  });

  final EpisodeCardRun run;
  final EpisodeCardInfo info;
  final String status;
  final Widget? artwork;

  /// Reads the current download speed in bytes/s (null if unknown).
  final Future<String?> Function()? speed;

  /// The player's buttons are up: step back so they read.
  final bool dimmed;

  /// How much is already watched (0–1), as a red part of the loading line.
  final double progress;

  @override
  State<EpisodeLoadingCard> createState() => _EpisodeLoadingCardState();
}

class _EpisodeLoadingCardState extends State<EpisodeLoadingCard>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  Duration _last = Duration.zero;
  bool _still = false;

  @override
  void initState() {
    super.initState();
    widget.run.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still =
        PerformancePrefs.enabled || MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(EpisodeLoadingCard old) {
    super.didUpdateWidget(old);
    if (old.run == widget.run) return;
    old.run.removeListener(_changed);
    widget.run.addListener(_changed);
    _sync();
  }

  void _changed() {
    _sync();
    if (mounted) setState(() {});
  }

  /// Without motion only the hold needs a clock.
  void _sync() {
    final run = widget.run;
    final wanted = run.active && !(_still && run.up && run._leftAt < 0);
    if (wanted && !_ticker.isActive) {
      _last = Duration.zero;
      unawaited(_ticker.start());
    } else if (!wanted && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _tick(Duration now) {
    final run = widget.run;
    if (_still && run._leftAt >= 0) return run.dismiss();
    run.advance((now - _last).inMilliseconds);
    _last += Duration(milliseconds: (now - _last).inMilliseconds);
    if (_still) _sync();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.run.removeListener(_changed);
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final run = widget.run;
    if (!run.active) return const SizedBox.shrink();
    if (!run.up) {
      return run._solid
          ? const ColoredBox(color: _black, child: SizedBox.expand())
          : const SizedBox.shrink();
    }
    final t = _still ? 100000 : run._ms - EpisodeCardRun.holdMs;
    final gone = run._leftAt < 0 ? -1 : run._ms - run._leftAt;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final cover =
        (run._solid ? 1.0 : _part(t, 0, 160)) *
        (1 - _part(gone, 50, EpisodeCardRun.leaveMs));
    return Semantics(
      container: true,
      label: {
        widget.info.show,
        widget.info.name,
        widget.info.meta,
        widget.status,
      }.where((s) => s.isNotEmpty).join(', '),
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: RepaintBoundary(
            child: Opacity(
              opacity: cover,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: _black),
                  if (widget.artwork != null)
                    Opacity(
                      opacity:
                          0.3 * _part(t, 0, 600) * (1 - _part(gone, 0, 100)),
                      child: widget.artwork,
                    ),
                  DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: rtl
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        end: rtl ? Alignment.centerLeft : Alignment.centerRight,
                        colors: [
                          _black.withValues(alpha: 0.85),
                          _black.withValues(alpha: 0.33),
                        ],
                      ),
                    ),
                  ),
                  AnimatedOpacity(
                    opacity: widget.dimmed ? 0.15 : 1,
                    duration: const Duration(milliseconds: 140),
                    child: LayoutBuilder(
                      builder: (context, box) =>
                          _content(box.biggest, t, gone, rtl),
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

  Widget _content(Size size, int t, int gone, bool rtl) {
    if (size.isEmpty) return const SizedBox.shrink();
    final info = widget.info;
    final from = widget.run._from == info.number ? null : widget.run._from;
    final rolled = from != null && info.number != null;
    // The small portrait video box gets its own proportions, not a shrunken page.
    final small = size.width < 500;
    final k = small
        ? [size.width / 316, size.height / 178, 1.3].reduce(math.min)
        : [size.width / 760, size.height / 352, 1.6].reduce(math.min);
    final film = info.number == null;
    final ruleX =
        size.width * (small ? (film ? 0.07 : 0.37) : (film ? 0.084 : 0.363));
    final left = ruleX + k * (small ? 17 : 36);
    final width = math.max(1.0, size.width - left - k * (small ? 16 : 44));
    final fade = 1 - _part(gone, 0, 90);

    Widget row(int i, String text, TextStyle style, int lines) {
      final p = rolled
          ? _part(t, 60, 260)
          : _ease(_part(t, 300 + 80 * i, 680 + 80 * i));
      return Transform.translate(
        offset: Offset(rolled ? 0 : (p - 1) * 16 * k * (rtl ? -1 : 1), 0),
        child: Opacity(
          opacity: p,
          child: Text(
            text,
            maxLines: lines,
            overflow: TextOverflow.ellipsis,
            textScaler: TextScaler.noScaling,
            style: style,
          ),
        ),
      );
    }

    // On the watch page the show's name is already right below the box.
    final withShow =
        info.show.isNotEmpty &&
        info.show != info.name &&
        (!small || size.height > 260);
    final status = rolled ? _part(t, 60, 260) : _ease(_part(t, 540, 900));
    final statusStyle = _nunito(k * (small ? 11 : 13), 500, _dim);
    return Opacity(
      opacity: fade,
      child: Stack(
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _NumberPainter(
                number: info.number,
                from: rolled ? from : null,
                t: t,
                cut:
                    (rolled ? 1 : _ease(_part(t, 100, 520))) *
                    (1 - _part(gone, 0, 120)),
                k: k,
                small: small,
                ruleX: ruleX,
                rtl: rtl,
              ),
            ),
          ),
          PositionedDirectional(
            start: left,
            top: 0,
            bottom: 0,
            width: width,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (withShow)
                  row(
                    0,
                    info.show,
                    _nunito(k * (small ? 12 : 16), 700, _soft),
                    1,
                  ),
                if (withShow) SizedBox(height: 3 * k),
                row(
                  1,
                  info.name,
                  _title(k * (small ? 19 : 38)).copyWith(height: 1.185),
                  2,
                ),
                if (info.meta.isNotEmpty) ...[
                  SizedBox(height: k * (small ? 3 : 6)),
                  row(
                    2,
                    info.meta,
                    _nunito(k * (small ? 12 : 16), 500, _soft),
                    1,
                  ),
                ],
                SizedBox(height: k * (small ? 13 : 22)),
                Opacity(
                  opacity: status,
                  child: SizedBox(
                    width: small ? width : math.min(width, 260 * k),
                    child: Column(
                      children: [
                        SizedBox(
                          height: 3 * k,
                          width: double.infinity,
                          child: CustomPaint(
                            painter: _LinePainter(
                              at: _still ? null : t,
                              rtl: rtl,
                              progress: widget.progress,
                            ),
                          ),
                        ),
                        SizedBox(height: k * (small ? 5 : 8)),
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                widget.status,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textScaler: TextScaler.noScaling,
                                style: statusStyle,
                              ),
                            ),
                            if (widget.speed != null)
                              Padding(
                                padding: EdgeInsetsDirectional.only(
                                  start: 10 * k,
                                ),
                                child: _Speed(
                                  read: widget.speed!,
                                  style: _nunito(
                                    statusStyle.fontSize!,
                                    700,
                                    _ink,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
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
}

TextStyle _nunito(double size, int weight, Color color) => TextStyle(
  fontFamily: 'Nunito',
  fontSize: size,
  color: color,
  height: 1.364, // the font's own, as Android draws it
  letterSpacing: 0,
  decoration: TextDecoration.none,
  fontWeight: FontWeight.values[(weight ~/ 100) - 1],
  fontVariations: [FontVariation('wght', weight.toDouble())],
);

TextStyle _title(double size) => TextStyle(
  fontFamily: 'EpisodeCard',
  fontSize: size,
  color: _ink,
  letterSpacing: 0,
  decoration: TextDecoration.none,
  fontWeight: FontWeight.w600,
);

class _NumberPainter extends CustomPainter {
  const _NumberPainter({
    required this.number,
    required this.from,
    required this.t,
    required this.cut,
    required this.k,
    required this.small,
    required this.ruleX,
    required this.rtl,
  });

  final String? number;
  final String? from;
  final int t;
  final double cut;
  final double k;
  final bool small;
  final double ruleX;
  final bool rtl;

  @override
  void paint(Canvas canvas, Size size) {
    double side(double x) => rtl ? size.width - x : x;
    final half = k * (small ? 1.5 : 2.5);
    // On a tall screen the cut stays as long as the card, not the screen.
    final ruleH = math.min(size.height * 0.78, k * (small ? 160 : 317));
    canvas.save();
    canvas.translate(side(ruleX), (size.height - ruleH) / 2);
    canvas.scale(1, cut);
    canvas.drawPath(
      Path()
        ..quadraticBezierTo(half * 1.6, ruleH * 0.45, 0, ruleH)
        ..quadraticBezierTo(-half * 1.6, ruleH * 0.45, 0, 0),
      Paint()..color = _red,
    );
    canvas.restore();

    final number = this.number;
    if (number == null) return;
    var fontSize = k * (small ? 118.0 : 250.0);
    TextPainter lay(String text, double opacity) => TextPainter(
      textDirection: TextDirection.ltr,
      text: TextSpan(
        text: text,
        style: _title(fontSize).copyWith(
          letterSpacing: -0.02 * fontSize,
          color: _ink.withValues(alpha: opacity),
        ),
      ),
    )..layout();
    // The one being replaced has to fit as well.
    var widest = 0.0;
    for (final text in [number, ?from]) {
      final measured = lay(text, 1);
      widest = math.max(widest, measured.width);
      measured.dispose();
    }
    final room = ruleX - k * (small ? 32 : 64);
    if (widest > room) fontSize *= room / widest;
    final digits = fontSize * 0.72;
    final x = side(ruleX - k * (small ? 11 : 26));
    final baseline = (size.height + digits) / 2;

    void draw(String text, double dy, double opacity) {
      if (opacity <= 0) return;
      final painter = lay(text, opacity);
      final ascent = painter.computeDistanceToActualBaseline(
        TextBaseline.alphabetic,
      );
      painter.paint(
        canvas,
        Offset(rtl ? x : x - painter.width, baseline - ascent + dy),
      );
      painter.dispose();
    }

    final old = from;
    if (old != null) {
      final p = _ease(_part(t, 180, 520));
      final up = (double.tryParse(number) ?? 0) >= (double.tryParse(old) ?? 0)
          ? 1
          : -1;
      draw(old, -up * p * digits * 0.6, 1 - p);
      draw(number, up * (1 - p) * digits * 0.6, p);
      return;
    }
    final p = _ease(_part(t, 120, 740));
    if (p >= 1) return draw(number, 0, 1);
    // A block with a ragged, dripping lower edge pulled down over the number.
    final inkW = widest * 1.1;
    final random = math.Random(41);
    const streaks = 46;
    final step = inkW / streaks;
    final ink = Path()..moveTo(0, -digits);
    for (var i = 0; i < streaks; i++) {
      ink
        ..lineTo(i * step, digits * 1.08)
        ..lineTo(
          (i + 0.5) * step,
          digits *
              (1.12 + 0.1 * math.sin(i * 0.3) + 0.22 * random.nextDouble()),
        );
    }
    ink
      ..lineTo(inkW, digits * 1.08)
      ..lineTo(inkW, -digits)
      ..close();
    canvas.save();
    canvas.clipPath(
      ink.shift(
        Offset(rtl ? x : x - inkW, baseline - digits - (1 - p) * digits * 1.45),
      ),
    );
    draw(number, 0, 1);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_NumberPainter old) =>
      old.t != t ||
      old.cut != cut ||
      old.number != number ||
      old.from != from ||
      old.k != k ||
      old.ruleX != ruleX ||
      old.rtl != rtl;
}

/// The thin line with a light running along it.
class _LinePainter extends CustomPainter {
  const _LinePainter({
    required this.at,
    required this.rtl,
    required this.progress,
  });

  /// Milliseconds, or null to keep it still.
  final int? at;
  final bool rtl;
  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final track = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(size.height / 2),
    );
    canvas.drawRRect(track, Paint()..color = const Color(0x29FFFFFF));
    if (progress > 0) {
      final done = size.width * progress.clamp(0.0, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(rtl ? size.width - done : 0, 0, done, size.height),
          Radius.circular(size.height / 2),
        ),
        Paint()..color = _red,
      );
    }
    final at = this.at;
    if (at == null) return;
    final loop = (at % 1150) / 1150;
    final p = (0.5 - 0.5 * math.cos(loop * math.pi)) * 1.4 - 0.4;
    final start = size.width * (rtl ? 0.6 - p : p);
    canvas.clipRRect(track);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(start, 0, size.width * 0.4, size.height),
        Radius.circular(size.height / 2),
      ),
      Paint()..color = _ink,
    );
  }

  @override
  bool shouldRepaint(_LinePainter old) =>
      old.at != at || old.rtl != rtl || old.progress != progress;
}

class _Speed extends StatefulWidget {
  const _Speed({required this.read, required this.style});

  final Future<String?> Function() read;
  final TextStyle style;

  @override
  State<_Speed> createState() => _SpeedState();
}

class _SpeedState extends State<_Speed> {
  /// A dip shorter than this keeps the last value, so a bursty connection
  /// doesn't make it blink.
  static const _hold = 2500;
  static const _every = 700;

  String _text = '';
  int _quiet = 0;
  bool _reading = false;
  late final Timer _timer = Timer.periodic(
    const Duration(milliseconds: _every),
    (_) => _poll(),
  );

  @override
  void initState() {
    super.initState();
    _timer;
  }

  Future<void> _poll() async {
    if (_reading) return;
    _reading = true;
    double bytes = 0;
    try {
      bytes = double.tryParse(await widget.read() ?? '') ?? 0;
    } catch (_) {
      // No reading this time.
    } finally {
      _reading = false;
    }
    if (!mounted) return;
    _quiet = bytes >= 1024 ? 0 : _quiet + _every;
    final next = bytes >= 1024 * 1024
        ? '${(bytes / 1048576).toStringAsFixed(1)} MB/s'
        : bytes >= 1024
        ? '${bytes ~/ 1024} KB/s'
        : _quiet > _hold
        ? ''
        : _text;
    if (next != _text) setState(() => _text = next);
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Text(
    _text,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    textScaler: TextScaler.noScaling,
    style: widget.style,
  );
}
