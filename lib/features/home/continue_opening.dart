import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';

import '../../core/cache/app_image_cache.dart';
import '../../core/logging/app_logger.dart';
import '../../core/models/episode.dart';
import '../../core/playback/watch_history.dart';
import '../../core/ui/continue_card.dart';
import '../../core/ui/native_cover_provider.dart';
import '../../core/ui/performance_prefs.dart';
import '../../l10n/l10n.dart';
import '../player/episode_loading_card.dart';

/// A tapped Continue Watching card: where it sits and what it shows.
typedef ContinueTap = ({Rect from, String? imageUrl});

/// The poster as the popup shows it. Home loads it first, so the card does not
/// start growing out of an empty box.
ImageProvider? continuePoster(HistoryEntry entry, ContinueTap tap) {
  final url = tap.imageUrl;
  return url == null || url.isEmpty
      ? null
      : ResizeImage(
          nativeCoverProvider(url, entry.coverHeaders),
          width: 1080,
          policy: ResizeImagePolicy.fit,
        );
}

/// The downloaded file behind [continuePoster], for the Android player to show
/// at once. Null when it is not a plain download (some sources fetch their own).
Future<String?> continuePosterFile(ContinueTap tap) async {
  final url = tap.imageUrl;
  if (url == null || url.isEmpty) return null;
  try {
    return (await AppImageCache.manager.getFileFromCache(url))?.file.path;
  } catch (e, st) {
    AppLogger.instance.logError(e, st);
    return null;
  }
}

/// The tapped Continue Watching card grows into the episode card while its
/// episode list loads, then moves to where the video will be. Closing it before
/// that puts the card back and nothing plays.
class ContinueOpeningRoute extends PopupRoute<void> {
  ContinueOpeningRoute({
    required this.entry,
    required this.tap,
    required this.load,
    required this.onReady,
    required this.onEmpty,
    required this.upright,
    this.edgeToEdge = false,
  });

  final HistoryEntry entry;
  final ContinueTap tap;
  final Future<List<Episode>> Function() load;

  /// The card is where the video goes (or centred, for a landscape player).
  final void Function(List<Episode> episodes, EpisodeCardRun run) onReady;
  final VoidCallback onEmpty;

  /// The player opens on its portrait page, with the video in a box on top.
  final bool upright;
  final bool edgeToEdge;

  @override
  Color? get barrierColor => null;
  @override
  bool get barrierDismissible => false;
  @override
  String? get barrierLabel => null;
  @override
  Duration get transitionDuration => PerformancePrefs.enabled
      ? Duration.zero
      : const Duration(milliseconds: 460);
  @override
  Duration get reverseTransitionDuration => PerformancePrefs.enabled
      ? Duration.zero
      : const Duration(milliseconds: 300);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => _ContinueOpening(route: this, animation: animation);
}

/// Where a portrait player puts its video, as the players lay it out.
Rect portraitVideoRect(Size screen, double top, {bool edgeToEdge = false}) {
  final margin = edgeToEdge ? 0.0 : 12.0;
  final width = screen.width - 2 * margin;
  return Rect.fromLTWH(
    margin,
    top + 4,
    width,
    math.min(width * 9 / 16, screen.height * 0.38),
  );
}

/// The episode of [entry] in [episodes]: by id, else by number, else -1.
int continueEpisodeIndex(HistoryEntry entry, List<Episode> episodes) {
  final index = episodes.indexWhere((e) => e.id == entry.episodeId);
  return index >= 0 || entry.episodeNumber == null
      ? index
      : episodes.indexWhere((e) => e.number == entry.episodeNumber);
}

class _ContinueOpening extends StatefulWidget {
  const _ContinueOpening({required this.route, required this.animation});

  final ContinueOpeningRoute route;
  final Animation<double> animation;

  @override
  State<_ContinueOpening> createState() => _ContinueOpeningState();
}

class _ContinueOpeningState extends State<_ContinueOpening>
    with SingleTickerProviderStateMixin {
  final _run = EpisodeCardRun()..begin(hold: false);
  late final _up = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  );

  /// A slight bounce on the way out, none on the way back.
  late final _open = CurvedAnimation(
    parent: widget.animation,
    curve: const Cubic(0.22, 1.1, 0.36, 1),
    reverseCurve: Curves.easeInCubic,
  );
  late final Color _glow =
      PosterPaletteCache.lookup(widget.route.tap.imageUrl ?? '') ??
      Colors.transparent;

  Episode? _episode;
  bool _ready = false;
  double _drag = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final route = widget.route;
    var episodes = const <Episode>[];
    try {
      episodes = await route.load();
    } catch (e, st) {
      AppLogger.instance.logError(e, st);
    }
    // Closed meanwhile, or something else opened on top.
    if (!mounted || !route.isCurrent) return;
    if (episodes.isEmpty) {
      Navigator.of(context).pop();
      route.onEmpty();
      return;
    }
    final index = continueEpisodeIndex(route.entry, episodes);
    setState(() {
      _ready = true;
      _drag = 0;
      _episode = episodes[math.max(index, 0)];
    });
    if (PerformancePrefs.enabled || MediaQuery.disableAnimationsOf(context)) {
      _up.value = 1;
    } else {
      // Opening the player blocks this thread, so not while the card is visibly
      // moving: from here it has a pixel or two to go.
      await _up.animateTo(0.85).orCancel.catchError((_) {});
      if (mounted) unawaited(_up.forward());
    }
    if (mounted && route.isCurrent) route.onReady(episodes, _run);
  }

  @override
  void dispose() {
    _open.dispose();
    _up.dispose();
    _run.dispose();
    super.dispose();
  }

  void _cancel() {
    if (!_ready && widget.route.isCurrent) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final entry = route.entry;
    final screen = MediaQuery.sizeOf(context);
    final padding = MediaQuery.viewPaddingOf(context);
    final video = portraitVideoRect(
      screen,
      padding.top,
      edgeToEdge: route.edgeToEdge,
    );
    final box = portraitVideoRect(screen, 0).size;
    final low = padding.top + 12 + box.height / 2;
    final high = screen.height - padding.bottom - 24 - box.height / 2;
    final middle = Rect.fromCenter(
      center: Offset(
        screen.width / 2,
        route.tap.from.center.dy.clamp(low, math.max(low, high)),
      ),
      width: box.width,
      height: box.height,
    );
    final info = EpisodeCardInfo.of(
      context,
      show: entry.showTitle,
      isMovie: false,
      episode:
          _episode ??
          (entry.episodeNumber == null
              ? null
              : Episode(
                  id: entry.episodeId,
                  title: '',
                  number: entry.episodeNumber,
                  url: '',
                )),
    );
    final image = continuePoster(entry, route.tap);
    final poster = image == null
        ? null
        : Image(
            image: image,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          );
    final card = GestureDetector(
      onTap: () {},
      onVerticalDragUpdate: _ready
          ? null
          : (d) => setState(() => _drag = math.max(0, _drag + d.delta.dy)),
      onVerticalDragEnd: _ready
          ? null
          : (d) => _drag > 70 || (d.primaryVelocity ?? 0) > 700
                ? _cancel()
                : setState(() => _drag = 0),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0xFF0A0A0B)),
          ?poster,
          FadeTransition(
            opacity: CurvedAnimation(
              parent: widget.animation,
              curve: const Interval(0.15, 0.8),
            ),
            // Laid out at its final size and scaled, so growing costs no layout.
            child: FittedBox(
              fit: BoxFit.cover,
              child: SizedBox.fromSize(
                size: box,
                child: EpisodeLoadingCard(
                  run: _run,
                  info: info,
                  status: context.l10n.playerCardFinding,
                  artwork: poster,
                  progress: entry.progress,
                ),
              ),
            ),
          ),
          if (!_ready)
            PositionedDirectional(
              top: 4,
              end: 4,
              child: FadeTransition(
                opacity: widget.animation,
                child: IconButton(
                  onPressed: _cancel,
                  tooltip: context.l10n.cancel,
                  icon: const DecoratedBox(
                    decoration: BoxDecoration(
                      color: Color(0x80000000),
                      shape: BoxShape.circle,
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(6),
                      child: Icon(Icons.close, size: 18, color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    return AnimatedBuilder(
      animation: Listenable.merge([widget.animation, _up]),
      child: card,
      builder: (context, card) {
        final open = _open.value;
        final shown = widget.animation.value;
        final up = Curves.easeOutCubic.transform(_up.value);
        var rect = Rect.lerp(route.tap.from, middle, open)!;
        if (route.upright) rect = Rect.lerp(rect, video, up)!;
        final radius = lerpDouble(
          lerpDouble(14, 22, shown),
          route.upright && route.edgeToEdge ? 0 : 18,
          up,
        )!;
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _cancel,
                child: ColoredBox(
                  color: Colors.black.withValues(
                    alpha: lerpDouble(0.6 * shown, 1, up)!,
                  ),
                ),
              ),
            ),
            Positioned.fromRect(
              rect: rect.shift(Offset(0, _drag * shown)),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(radius),
                  boxShadow: [
                    BoxShadow(
                      color: _glow.withValues(
                        alpha: _glow.a * 0.35 * shown * (1 - up),
                      ),
                      blurRadius: 60,
                      spreadRadius: 4,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(radius),
                  child: card,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
