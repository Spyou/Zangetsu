part of 'player_screen.dart';

class _GlassDock extends StatefulWidget {
  const _GlassDock({required this.screen, required this.visible});

  final _PlayerScreenState screen;
  final bool visible;

  @override
  State<_GlassDock> createState() => _GlassDockState();
}

class _GlassDockState extends State<_GlassDock>
    with SingleTickerProviderStateMixin {
  final _lifecycle = ValueNotifier<AppLifecycleState?>(
    WidgetsBinding.instance.lifecycleState,
  );
  late final AppLifecycleListener _listener;
  String? _requestedLogo;
  Future<Uint8List?>? _logoBytes;
  late final AnimationController _appearance;
  late final Animation<double> _surfaceScale;
  bool _paintControls = false;

  Future<Uint8List?> _loadLogo(String url, Map<String, String> headers) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(Uri.parse(url));
      request.followRedirects = false;
      headers.forEach((name, value) => request.headers.set(name, value));
      final response = await request.close().timeout(const Duration(seconds: 5));
      if (response.statusCode != HttpStatus.ok) return null;
      final data = BytesBuilder(copy: false);
      await for (final bytes in response.timeout(const Duration(seconds: 5))) {
        if (data.length + bytes.length > 4 * 1024 * 1024) return null;
        data.add(bytes);
      }
      return data.takeBytes();
    } on Exception {
      return null;
    } finally {
      client.close(force: true);
    }
  }


  @override
  void initState() {
    super.initState();
    _paintControls = widget.visible;
    _appearance = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..addStatusListener((status) {
      if (status == AnimationStatus.dismissed && !widget.visible && _paintControls) {
        setState(() => _paintControls = false);
      }
    });
    _surfaceScale = Tween<double>(begin: .97, end: 1).animate(_appearance);
    if (widget.visible) _appearance.animateTo(1, curve: Curves.easeOutCubic);
    _listener = AppLifecycleListener(
      onStateChange: (state) => _lifecycle.value = state,
    );
  }

  @override
  void didUpdateWidget(covariant _GlassDock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible == oldWidget.visible) return;
    if (widget.visible) {
      _paintControls = true;
      _appearance.animateTo(1, curve: Curves.easeOutCubic);
    } else {
      _appearance.animateBack(0, curve: Curves.easeOutCubic);
    }
  }

  @override
  void dispose() {
    _appearance.dispose();
    _listener.dispose();
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
    opacity: _appearance,
    child: _paintControls
        ? IgnorePointer(
            ignoring: !widget.visible,
            child: ExcludeSemantics(
              excluding: !widget.visible,
              child: _buildControls(context),
            ),
          )
        : const SizedBox.shrink(),
  );

  Widget _buildControls(BuildContext context) {
    final screen = widget.screen;
    final controller = screen._c;
    final player = controller.player;
    final l10n = context.l10n;
    final prefs = sl<PlaybackPrefs>();

    return FutureBuilder<bool>(
      future: prefs.playerGlassBlur == PlaybackPrefs.playerGlassOff
          ? null
          : screen._glassBlurSupported,
      builder: (context, device) => ValueListenableBuilder(
        valueListenable: _lifecycle,
        builder: (context, lifecycle, _) => LayoutBuilder(
          builder: (context, constraints) {
            final compact = constraints.maxHeight < 280;
            final wide = constraints.maxWidth >= 560;
            final mediaPadding = MediaQuery.paddingOf(context);
            final base = wide ? 20.0 : 12.0;
            // iPhone has no system-bar fallback like the native Android player,
            // so keep the notch inset there whatever the setting says.
            final side = (prefs.playerRespectNotch || Platform.isIOS)
                ? math.max(math.max(mediaPadding.left, mediaPadding.right), base)
                : base;
            final active = controller.state.active;
            final live = prefs.playerGlassBlur != PlaybackPrefs.playerGlassOff &&
                device.data == true &&
                lifecycle == AppLifecycleState.resumed &&
                active != null &&
                !active.isDrm;
            Widget glass(Widget child) => _GlassSurface(
              live: live, scale: _surfaceScale, child: child,
            );
            Widget dock(List<Widget> actions, {bool top = false}) => glass(
              SizedBox(
                height: top ? 52 : 50,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(mainAxisSize: MainAxisSize.min, children: actions),
                ),
              ),
            );
            Widget button(
              GlassSymbol symbol, String label, VoidCallback? action, {double size = 48, double iconSize = 22}
            ) => _GlassPressTarget(
              enabled: action != null,
              child: IconButton(
                color: Colors.white,
                iconSize: iconSize,
                constraints: BoxConstraints.tightFor(width: size, height: size),
                padding: EdgeInsets.zero,
                alignment: Alignment.center,
                tooltip: label,
                icon: GlassSymbolIcon(symbol, size: iconSize),
                onPressed: action == null ? null : () {
                  action();
                  screen._bumpControls();
                },
              ),
            );

            return Stack(
              fit: StackFit.expand,
              children: [
                const IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black54, Colors.transparent,
                          Colors.transparent, Colors.black54],
                        stops: [0, .32, .55, 1],
                      ),
                    ),
                  ),
                ),
                SafeArea(
                  left: false,
                  right: false,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      side, wide ? 12 : 8, side, wide ? 14 : 10,
                    ),
                    child: Stack(children: [
                      Align(
                        alignment: AlignmentDirectional.topEnd,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: dock([
                                  if (screen._pipSupported)
                                    button(GlassSymbol.pip, l10n.pictureInPicture, screen._enterPip, size: 50),
                                  button(GlassSymbol.rotate, l10n.orientationLock, screen._toggleOrientation, size: 50),
                                  if (screen._room.room != null)
                                    button(GlassSymbol.groups, l10n.watchTogether, () => screen.setState(() => screen._chatOpen = !screen._chatOpen), size: 50)
                                  else if (sl.isRegistered<CastController>() && sl<CastController>().castSupported)
                                    button(GlassSymbol.cast, l10n.cast, () => sl<CastController>().pickDevice(), size: 50),
                                  button(GlassSymbol.settings, l10n.settingsTitle, screen._openSettings, size: 50),
                                  button(GlassSymbol.lock, l10n.lockControls, screen._toggleLock, size: 50),
                                ], top: true),
                              ),
                            ),
                            const SizedBox(width: 12),
                            glass(button(GlassSymbol.back, l10n.back,
                                screen._handlePlayerBack, size: 52)),
                          ],
                        ),
                      ),
                      Align(
                        alignment: Alignment.center,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            glass(button(GlassSymbol.rewind10, l10n.rewind10Seconds,
                                () => controller.seekBy(const Duration(seconds: -10)), size: 60, iconSize: 28)),
                            SizedBox(width: wide ? 68 : 28),
                            StreamBuilder<bool>(
                              stream: player.stream.playing,
                              initialData: player.state.playing,
                              builder: (context, snapshot) {
                                final playing = snapshot.data == true;
                                return glass(button(
                                  playing ? GlassSymbol.pause : GlassSymbol.play,
                                  playing ? l10n.pause : l10n.play,
                                  controller.togglePlay,
                                  size: 70,
                                  iconSize: 36,
                                ));
                              },
                            ),
                            SizedBox(width: wide ? 68 : 28),
                            glass(button(GlassSymbol.forward10, l10n.forward10Seconds,
                                () => controller.seekBy(const Duration(seconds: 10)), size: 60, iconSize: 28)),
                          ],
                        ),
                      ),
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: StreamBuilder<Duration>(
                          stream: player.stream.duration,
                          initialData: player.state.duration,
                          builder: (context, snapshot) {
                            final duration = snapshot.data ?? Duration.zero;
                            if (duration > Duration.zero && duration != screen._duration) {
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                if (mounted && screen.mounted && screen._duration != duration) {
                                  screen.setState(() => screen._duration = duration);
                                }
                              });
                            }

                            return StreamBuilder<Duration>(
                              stream: screen._positionBySecond,
                              initialData: player.state.position,
                              builder: (context, snapshot) {
                                final position = snapshot.data ?? Duration.zero;
                                final skip = widget.visible && !screen._upNext
                                    ? screen._skipButtonFor(position, controlsVisible: true)
                                    : null;
                                final rate = player.state.rate;
                                final remaining = duration - position;
                                final endsAt = remaining > Duration.zero && rate > 0
                                    ? TimeOfDay.fromDateTime(DateTime.now().add(
                                        Duration(milliseconds: (remaining.inMilliseconds / rate).round()),
                                      ))
                                    : null;
                                return Column(
                                  mainAxisSize: MainAxisSize.min,
                                  crossAxisAlignment: CrossAxisAlignment.stretch,
                                  children: [
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.end,
                                      children: [
                                        Expanded(child: _title(context, logoHeight: compact ? 34 : 46)),
                                        if (endsAt != null || skip != null) ...[
                                          const SizedBox(width: 12),
                                          Column(
                                            mainAxisSize: MainAxisSize.min,
                                            crossAxisAlignment: CrossAxisAlignment.end,
                                            children: [
                                              if (skip != null)
                                                KeyedSubtree(
                                                  key: screen._glassSkipPlacementKey,
                                                  child: skip,
                                                ),
                                              if (skip != null && endsAt != null)
                                                const SizedBox(height: 10),
                                              if (endsAt != null)
                                                Text(
                                                  l10n.playerGlassEndsAt(
                                                    MaterialLocalizations.of(context).formatTimeOfDay(
                                                      endsAt, alwaysUse24HourFormat: true,
                                                    ),
                                                  ),
                                                  style: const TextStyle(
                                                    color: Color(0xD9FFFFFF),
                                                    fontSize: 13.5,
                                                    fontWeight: FontWeight.w400,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 10),
                                    if (duration > Duration.zero)
                                      PlayerSeekBar(
                                        controller: controller,
                                        duration: duration,
                                        onInteract: screen._bumpControls,
                                        showTimestamp: false,
                                        trackRowHeight: 26,
                                        trackInset: 0,
                                      ),
                                    const SizedBox(height: 12),
                                    Row(
                                      crossAxisAlignment: CrossAxisAlignment.center,
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Flexible(
                                          child: SingleChildScrollView(
                                            scrollDirection: Axis.horizontal,
                                            child: dock([
                                              if (controller.episodes.length > 1)
                                                button(
                                                  GlassSymbol.next,
                                                  l10n.nextEpisode2,
                                                  controller.hasPlayableNext ? screen._onNextTap : null,
                                                ),
                                              button(GlassSymbol.fit, _PlayerScreenState._fits[screen._fitIndex].$2, screen._cycleFit),
                                              button(GlassSymbol.cc, l10n.audioSubs,
                                                  () => screen._openAudioSubsSheet(focus: AudioSubsFocus.subtitles)),
                                              button(GlassSymbol.headphones, l10n.audioSubs,
                                                  () => screen._openAudioSubsSheet(focus: AudioSubsFocus.audio)),
                                              button(GlassSymbol.layers, l10n.moreSources, screen._openSourceSheet),
                                              button(GlassSymbol.more, l10n.more,
                                                  () => screen._openWatchMorePanel(fromGlass: true)),
                                            ]),
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        glass(Container(
                                          height: 50,
                                          padding: const EdgeInsets.symmetric(horizontal: 20),
                                          alignment: Alignment.center,
                                          child: Text(
                                            '${_PlayerScreenState._fmtDur(position)} / ${_PlayerScreenState._fmtDur(duration)}',
                                            textDirection: TextDirection.ltr,
                                            style: const TextStyle(
                                              color: Color(0xF2FFFFFF),
                                              fontSize: 14.5,
                                              fontWeight: FontWeight.w400,
                                              fontFeatures: [FontFeature.tabularFigures()],
                                            ),
                                          ),
                                        )),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            );
                          },
                        ),
                      ),
                    ]),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _title(BuildContext context, {required double logoHeight}) {
    final screen = widget.screen;
    final controller = screen._c;
    final logo = screen._loadingLogo;
    final fallback = Text(screen.widget.showTitle ?? '', maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold));
    final index = controller.state.currentIndex;
    final episodes = controller.episodes;
    final episode = index >= 0 && index < episodes.length ? episodes[index] : null;
    final number = episode == null ? null : seasonEpisodeOf(episodes, episode) ?? episodeNumberInt(episode);
    final season = episode?.season;
    final l10n = context.l10n;
    final caption = [
      if (number != null)
        season == null ? l10n.playerGlassEpisode('$number') : l10n.continueSeasonEpisode(season, '$number'),
      if (episode != null)
        cleanNextEpisodeTitleText(episode: episode, index: index, showTitle: screen.widget.showTitle),
    ].where((part) => part.isNotEmpty).join(' • ');
    final logoHeaders = playbackArtworkHeaders(
      logo, screen.widget.cover, screen.widget.coverHeaders,
    );
    Widget artwork = fallback;
    if (logo != null) {
      if (logoHeaders == null || logoHeaders.isEmpty) {
        artwork = CachedNetworkImage(
          imageUrl: logo,
          cacheManager: AppImageCache.manager,
          height: logoHeight,
          width: 200,
          fit: BoxFit.contain,
          alignment: AlignmentDirectional.centerStart.resolve(
            Directionality.of(context),
          ),
          fadeInDuration: Duration.zero,
          errorWidget: (_, _, _) => fallback,
          placeholder: (_, _) => fallback,
        );
      } else {
        if (_requestedLogo != logo) {
          _requestedLogo = logo;
          _logoBytes = _loadLogo(logo, logoHeaders);
        }
        artwork = FutureBuilder<Uint8List?>(
          future: _logoBytes,
          builder: (context, snapshot) {
            final bytes = snapshot.data;
            if (bytes == null || bytes.isEmpty) return fallback;
            return Image.memory(bytes, height: logoHeight, width: 200, cacheWidth: 540,
              fit: BoxFit.contain, alignment: AlignmentDirectional.centerStart,
              errorBuilder: (_, _, _) => fallback,
            );
          },
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        artwork,
        if (!screen.widget.isMovie && caption.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            caption,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xEBFFFFFF),
              fontSize: 14.5,
              fontWeight: FontWeight.w400,
            ),
          ),
        ],
      ],
    );
  }
}

class _GlassPressTarget extends StatefulWidget {
  const _GlassPressTarget({required this.enabled, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<_GlassPressTarget> createState() => _GlassPressTargetState();
}

class _GlassPressTargetState extends State<_GlassPressTarget> {
  bool _pressed = false;

  void _press(bool pressed) {
    if (_pressed != pressed) setState(() => _pressed = pressed);
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: widget.enabled ? (_) => _press(true) : null,
    onPointerUp: (_) => _press(false),
    onPointerCancel: (_) => _press(false),
    child: AnimatedScale(
      scale: _pressed && widget.enabled ? .93 : 1,
      duration: const Duration(milliseconds: 90),
      curve: Curves.easeOutCubic,
      child: widget.child,
    ),
  );
}

class _GlassSurface extends StatelessWidget {
  const _GlassSurface({required this.live, required this.scale, required this.child});

  final bool live;
  final Animation<double> scale;
  final Widget child;

  static const _radius = BorderRadius.all(Radius.circular(100));
  static final _blur = ImageFilter.blur(
    sigmaX: 18,
    sigmaY: 18,
    tileMode: TileMode.clamp,
  );

  @override
  Widget build(BuildContext context) {
    final finish = _GlassChrome(live: live, child: child);
    return ScaleTransition(
      scale: scale,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          borderRadius: _radius,
          boxShadow: [
            BoxShadow(color: Color(0x2E000000), blurRadius: 8, offset: Offset(0, 2)),
          ],
        ),
        child: live
            ? ClipRRect(
                borderRadius: _radius,
                child: BackdropFilter(filter: _blur, child: finish),
              )
            : finish,
      ),
    );
  }
}

class _GlassChrome extends SingleChildRenderObjectWidget {
  const _GlassChrome({required this.live, required super.child});

  final bool live;

  @override
  _GlassRim createRenderObject(BuildContext context) => _GlassRim(live);

  @override
  void updateRenderObject(BuildContext context, _GlassRim renderObject) {
    renderObject.live = live;
  }
}

/// Caches geometry and paints at layout time. Moving and fading a pill reuses
/// its shaders and its rounded rects.
class _GlassRim extends RenderProxyBox {
  _GlassRim(this._live);

  static const _strokeWidth = 1.2;

  static const _liveTint = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x381A1A20), Color(0x4A101014)],
  );
  static const _liteTint = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x4D24262E), Color(0x6614161C)],
  );
  static const _sheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [Color(0x24FFFFFF), Color(0x00FFFFFF)],
    stops: [0, .28],
  );
  static const _bevel = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0x8CFFFFFF), Color(0x24FFFFFF), Color(0x1FFFFFFF), Color(0x66FFFFFF)],
    stops: [0, .40, .65, 1],
  );

  bool _live;
  Size? _cachedSize;
  RRect _outline = RRect.zero;
  RRect _inset = RRect.zero;
  final _livePaint = Paint();
  final _litePaint = Paint();
  final _sheenPaint = Paint();
  final _rimPaint = Paint()..style = PaintingStyle.stroke;

  set live(bool value) {
    if (_live == value) return;
    _live = value;
    markNeedsPaint();
  }

  @override
  void performLayout() {
    super.performLayout();
    if (size == _cachedSize) return;
    _cachedSize = size;
    if (size.isEmpty) return;
    final bounds = Offset.zero & size;
    final bevel = bounds.deflate(_strokeWidth / 2);
    _outline = RRect.fromRectAndRadius(bounds, Radius.circular(bounds.height / 2));
    _inset = RRect.fromRectAndRadius(bevel, Radius.circular(bevel.height / 2));
    _livePaint.shader = _liveTint.createShader(bounds);
    _litePaint.shader = _liteTint.createShader(bounds);
    _sheenPaint.shader = _sheen.createShader(bounds);
    _rimPaint
      ..strokeWidth = _strokeWidth
      ..shader = _bevel.createShader(bevel);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (size.isEmpty) return;
    final canvas = context.canvas;
    canvas.save();
    canvas.translate(offset.dx, offset.dy);
    canvas.drawRRect(_outline, _live ? _livePaint : _litePaint);
    canvas.drawRRect(_outline, _sheenPaint);
    canvas.drawRRect(_inset, _rimPaint);
    canvas.restore();
    super.paint(context, offset);
  }
}
