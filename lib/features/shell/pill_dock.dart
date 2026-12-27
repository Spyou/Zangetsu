import 'dart:async' show unawaited;
import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../core/mode/content_mode.dart';
import '../../core/theme/app_colors.dart';
import '../../core/ui/frosted_surface.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../l10n/l10n.dart';
import '../../l10n/ui_strings.dart';
import 'dock_icons.dart';
import 'mode_bar.dart';

/// The Pill navbar: a floating blurred bar where only the open tab shows its
/// name, inside a coloured pill. Tap a tab, or slide along the bar and let go.
///
/// The mode button makes the same bar grow upwards with the four modes on top.
/// The tabs never move, and the button becomes the ✕ that closes it.
class PillDock extends StatefulWidget {
  const PillDock({
    super.key,
    required this.tabs,
    required this.active,
    required this.iconBuilder,
    required this.onSelected,
    this.onProfileLongPress,
    this.collapsed = false,
    this.mode,
    this.modesOpen = false,
    this.reserveModes = true,
    this.haptics = true,
    this.onModeButton,
    this.onModeSelected,
  });

  final List<DockTab> tabs;
  final DockTab active;
  final Widget Function(
    DockTab tab, {
    required bool selected,
    required Color color,
  })
  iconBuilder;
  final ValueChanged<DockTab> onSelected;
  final VoidCallback? onProfileLongPress;

  /// Scrolled down: the open tab's name folds away and the bar draws in.
  final bool collapsed;

  /// The current mode, or null to leave the mode button out.
  final (ContentMode, StreamKind)? mode;
  final bool modesOpen;

  /// Keeps room for the open bar at all times, so opening it never changes the
  /// page's bottom inset (which would lay out every mounted tab again). The
  /// Settings preview never opens and turns this off.
  final bool reserveModes;

  /// Vibrate lightly on a tap, and at each tab while sliding.
  final bool haptics;
  final VoidCallback? onModeButton;
  final void Function(ContentMode mode, StreamKind kind)? onModeSelected;

  @override
  State<PillDock> createState() => _PillDockState();
}

const double _height = 56;
const double _modesHeight = 48;
const double _padH = 6;
const double _padV = 2;
const double _margin = 12;

/// Android's tap target floor is 48. The pill is drawn smaller than its cell.
const double _cellMin = 48;
const double _cellMax = 50;
const double _pillHeight = 44;
const double _icon = 24;
const double _gap = 7;

/// The drawn pill of a mode name inside its share of the strip.
const EdgeInsets _modeInset = EdgeInsets.fromLTRB(2, 8, 2, 4);

/// Space either side of the icon and name inside the pill.
const double _pillPad = 11;

/// Every move of the bar runs on this spring. It goes a few pixels past and
/// comes back, all pieces together, so the bar feels alive rather than solid.
final SpringDescription _spring = SpringDescription.withDampingRatio(
  mass: 1,
  stiffness: 380,
  ratio: 0.6,
);

/// Room above and beside the bar for that bounce, so it never moves the page
/// or gets cut short on a narrow phone.
const double _bounceRoom = 8;

/// For the fades and colours, which don't bounce.
const Duration _duration = Duration(milliseconds: 340);

TextStyle _labelStyle(BuildContext context) => DefaultTextStyle.of(
  context,
).style.copyWith(fontSize: 14, fontWeight: FontWeight.w600);

/// Touch feedback in the shape of the pill, though the whole cell takes the
/// tap. Has its own [Material]: ink is painted on the nearest one, and the
/// bar's sits underneath the coloured pill, which would hide it.
class _PillInk extends StatelessWidget {
  const _PillInk({
    required this.onTap,
    required this.child,
    this.onLongPress,
    this.splash = true,
    this.inset = const EdgeInsets.symmetric(
      vertical: (_height - _padV * 2 - _pillHeight) / 2,
    ),
  });

  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Off for the tabs: their splash is drawn in the pill, see [_PillSplash].
  final bool splash;

  /// How far inside the touch area the drawn pill is.
  final EdgeInsets inset;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      customBorder: _InsetStadium(inset),
      // The app's sparkle turns to grain at this size. Performance mode's "no
      // splash" is kept.
      splashFactory: splash && _splashes(context)
          ? InkRipple.splashFactory
          : NoSplash.splashFactory,
      splashColor: Colors.white.withValues(alpha: 0.18),
      highlightColor: Colors.white.withValues(alpha: 0.08),
      child: child,
    ),
  );
}

bool _splashes(BuildContext context) =>
    Theme.of(context).splashFactory != NoSplash.splashFactory;

/// The splash of a tab, drawn inside the moving pill so it travels with it. Ink
/// on the tab itself stays behind while the pill is still on its way, and the
/// two shapes show at once.
class _PillSplash extends CustomPainter {
  _PillSplash(this.progress, this.direction) : super(repaint: progress);

  final Animation<double> progress;
  final TextDirection direction;

  @override
  void paint(Canvas canvas, Size size) {
    final t = progress.value;
    if (t <= 0 || t >= 1) return;
    // From the icon outwards.
    final x = math.min(size.width / 2, _pillPad + _icon / 2);
    final center = Offset(
      direction == TextDirection.rtl ? size.width - x : x,
      size.height / 2,
    );
    canvas
      ..clipRRect(
        RRect.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(size.height / 2),
        ),
      )
      ..drawCircle(
        center,
        size.width * (0.15 + 0.95 * Curves.easeOutCubic.transform(t)),
        Paint()..color = Colors.white.withValues(alpha: 0.24 * (1 - t)),
      );
  }

  @override
  bool shouldRepaint(_PillSplash old) => direction != old.direction;
}

class _InsetStadium extends StadiumBorder {
  const _InsetStadium(this.inset);

  final EdgeInsets inset;

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      super.getOuterPath(inset.deflateRect(rect), textDirection: textDirection);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      super.getInnerPath(inset.deflateRect(rect), textDirection: textDirection);
}

/// Everything is laid out from three numbers, on every frame: where the pill
/// is, how far the bar is folded, and how far it has grown. Separate implicit
/// animations drifted apart, so the bar and its icons moved at their own speeds
/// and the shrink on scroll looked jumpy.
class _PillDockState extends State<PillDock> with TickerProviderStateMixin {
  // Unbounded, or the spring would be cut off at 0 and 1.
  late final _move = AnimationController.unbounded(vsync: this, value: 1);
  late final _fold = AnimationController.unbounded(
    vsync: this,
    value: _shut ? 1 : 0,
  );
  late final _grow = AnimationController.unbounded(
    vsync: this,
    value: _open ? 1 : 0,
  );
  late final _splash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );
  late final _frame = Listenable.merge([_move, _fold, _grow, _lean]);

  /// How much of the pill each tab had when the current move began. They add
  /// up to 1, so the bar's width never changes while the pill travels.
  late List<double> _from = _weightsFor(_target);
  late int _target = _activeTab;

  /// The tab under the finger while sliding, and how far the pill leans
  /// towards the finger.
  int? _slideTab;
  final _lean = ValueNotifier(0.0);
  double _leanFrom = 0;

  bool get _open => widget.modesOpen && widget.mode != null;
  bool get _shut => widget.collapsed && !_open;
  int get _activeTab => math.max(0, widget.tabs.indexOf(widget.active));

  List<double> _weightsFor(int tab) => [
    for (var i = 0; i < widget.tabs.length; i++) i == tab ? 1 : 0,
  ];

  double _weight(int tab) =>
      lerpDouble(_from[tab], tab == _target ? 1 : 0, _move.value)!;
  double get _leanNow => lerpDouble(_leanFrom, _lean.value, _move.value)!;

  /// The icon you land on pops, unless the pill was already there.
  double _iconScale(int tab) => tab == _target
      ? 1 - 0.25 * (1 - _from[tab]).clamp(0.0, 1.0) * (1 - _move.value)
      : 1;

  void _splashPill() {
    if (_splashes(context) && !MediaQuery.disableAnimationsOf(context)) {
      _splash.forward(from: 0);
    }
  }

  void _tapped(VoidCallback? action) {
    if (widget.haptics) unawaited(HapticFeedback.lightImpact());
    action?.call();
  }

  void _run(AnimationController controller, double to) {
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.value = to;
    } else {
      // Keeps its speed, so turning round halfway doesn't jolt.
      controller.animateWith(
        SpringSimulation(
          _spring,
          controller.value,
          to,
          controller.velocity,
          snapToEnd: true,
        ),
      );
    }
  }

  /// Sends the pill to [tab] from wherever it is now.
  void _aim(int tab, {double lean = 0}) {
    final weights = [for (var i = 0; i < _from.length; i++) _weight(i)];
    final leaning = _leanNow;
    _from = weights;
    _leanFrom = leaning;
    _target = tab;
    _lean.value = lean;
    _move.value = 0;
    _run(_move, 1);
  }

  @override
  void didUpdateWidget(PillDock old) {
    super.didUpdateWidget(old);
    if (widget.tabs.length != _from.length) {
      _slideTab = null;
      _lean.value = _leanFrom = 0;
      _target = _activeTab;
      _from = _weightsFor(_target);
      _move.value = 1;
    } else if (_slideTab == null && _target != _activeTab) {
      _aim(_activeTab);
    }
    final wasOpen = old.modesOpen && old.mode != null;
    if (_shut != (old.collapsed && !wasOpen)) {
      _run(_fold, _shut ? 1 : 0);
    }
    if (_open != wasOpen) _run(_grow, _open ? 1 : 0);
  }

  @override
  void dispose() {
    _move.dispose();
    _fold.dispose();
    _grow.dispose();
    _splash.dispose();
    _lean.dispose();
    super.dispose();
  }

  /// The mode button sits in the middle but is not a tab.
  int get _middle => widget.tabs.length ~/ 2;
  bool get _hasModes => widget.mode != null;
  int get _slots => widget.tabs.length + (_hasModes ? 1 : 0);
  int _slotOf(int tab) => _hasModes && tab >= _middle ? tab + 1 : tab;

  static bool _isMode(ModeChoice c, (ContentMode, StreamKind) mode) =>
      c.mode == mode.$1 && (c.mode != ContentMode.anime || c.kind == mode.$2);

  (String, TextStyle, TextScaler)? _measured;
  double _measuredRoom = 0;

  /// Room for the widest name, so the bar keeps one width on every tab.
  /// Measured again only when the names or the text settings change.
  double _labelRoom(BuildContext context, List<String> labels) {
    final style = _labelStyle(context);
    final scaler = MediaQuery.textScalerOf(context);
    final key = (labels.join('\n'), style, scaler);
    if (key == _measured) return _measuredRoom;
    var widest = 0.0;
    for (final label in labels) {
      final painter = TextPainter(
        text: TextSpan(text: label, style: style),
        maxLines: 1,
        textDirection: Directionality.of(context),
        textScaler: scaler,
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    _measured = key;
    return _measuredRoom = widest.ceilToDouble();
  }

  /// Equal shares of the bar, not the drawn cells: those shift as the pill
  /// moves, and reading them back would make the pill jitter.
  void _slide(Offset position, double width) {
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final x = (rtl ? width - position.dx : position.dx).clamp(0.0, width);
    final share = width / _slots;
    final slot = math.min(_slots - 1, x ~/ share);
    final int tab;
    if (_hasModes && slot == _middle) {
      // Over the mode button: stay with the tab on the nearer side.
      tab = x < (slot + 0.5) * share ? _middle - 1 : _middle;
    } else {
      tab = _hasModes && slot > _middle ? slot - 1 : slot;
    }
    final lean = ((x - (_slotOf(tab) + 0.5) * share) * 0.25).clamp(-8.0, 8.0);
    if (widget.haptics && _slideTab != null && _slideTab != tab) {
      unawaited(HapticFeedback.selectionClick());
    }
    if (tab == _target) {
      _lean.value = lean;
    } else {
      _aim(tab, lean: lean);
    }
    // Moving within one tab only leans the pill; nothing needs building.
    if (_slideTab != tab) setState(() => _slideTab = tab);
  }

  void _slideEnd() {
    final tab = _slideTab;
    if (tab == null) return;
    setState(() {
      _slideTab = null;
      _aim(tab);
    });
    if (widget.tabs[tab] != widget.active) {
      _splashPill();
      widget.onSelected(widget.tabs[tab]);
    }
  }

  void _slideCancel() {
    if (_slideTab == null) return;
    setState(() {
      _slideTab = null;
      _aim(_activeTab);
    });
  }

  @override
  Widget build(BuildContext context) {
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final reserved =
        _height +
        (_hasModes && widget.reserveModes ? _modesHeight + _bounceRoom : 0);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: reserved + bottomInset + _margin),
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          // The sides give up some margin, for the bounce of a full-width bar.
          padding: EdgeInsets.fromLTRB(
            _margin - _bounceRoom / 2,
            0,
            _margin - _bounceRoom / 2,
            bottomInset + _margin,
          ),
          child: LayoutBuilder(builder: _bar),
        ),
      ),
    );
  }

  Widget _bar(BuildContext context, BoxConstraints constraints) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : _duration;
    final tabs = widget.tabs;
    final mode = widget.mode;

    final accent = AppColors.accent;
    final pillColor = Color.alphaBlend(
      accent.withValues(alpha: 0.38),
      AppColors.surface,
    );
    final onPill = Color.lerp(accent, Colors.white, 0.8)!;
    final idle = AppColors.textPrimary.withValues(alpha: 0.95);

    final labels = [for (final t in tabs) t.localizedLabel(context)];
    final want = _icon + _gap + _labelRoom(context, labels) + _pillPad * 2;
    final inner = constraints.maxWidth - _bounceRoom - _padH * 2;
    final cell = ((inner - want) / (_slots - 1))
        .clamp(_cellMin, _cellMax)
        .toDouble();
    final openPill = math.max(
      cell,
      math.min(want, inner - cell * (_slots - 1)),
    );
    final room = math.max(0.0, openPill - _icon - _pillPad * 2);
    final selectedTab = _slideTab ?? _activeTab;

    // Built once here, not on every frame.
    final icons = [
      for (var i = 0; i < tabs.length; i++)
        widget.iconBuilder(
          tabs[i],
          selected: i == selectedTab,
          color: i == selectedTab ? onPill : idle,
        ),
    ];
    final modeButton = mode == null
        ? null
        : _ModeButton(
            open: _open,
            glyph: iconForMode(mode.$1, mode.$2),
            color: idle,
            duration: duration,
            onTap: () => _tapped(widget.onModeButton),
          );
    final modes = mode == null
        ? null
        : IgnorePointer(
            ignoring: !_open,
            child: ExcludeSemantics(
              excluding: !_open,
              // Or a keyboard still reaches the names nobody can see.
              child: ExcludeFocus(
                excluding: !_open,
                child: _modesRow(context, mode, duration),
              ),
            ),
          );

    return AnimatedBuilder(
      animation: _frame,
      builder: (context, _) {
        final fold = _fold.value;
        // Never below the closed bar: only the way up bounces.
        final grow = math.max(0.0, _grow.value);
        final pill = math.min(
          lerpDouble(openPill, cell, fold)!,
          inner + _bounceRoom - cell * (_slots - 1),
        );
        final rowWidth = pill + cell * (_slots - 1);
        // Drawn round once there is no name to make room for.
        final drawn = pill - (cell - _pillHeight) * fold;

        final cells = <Widget>[];
        var start = 0.0;
        var pillStart = 0.0;
        void add(double width, Widget child) {
          cells.add(
            PositionedDirectional(
              start: start,
              top: 0,
              bottom: 0,
              width: width,
              child: child,
            ),
          );
          start += width;
        }

        for (var i = 0; i < tabs.length; i++) {
          if (modeButton != null && i == _middle) add(cell, modeButton);
          final weight = _weight(i);
          pillStart += start * weight;
          add(
            cell + (pill - cell) * weight,
            _TabCell(
              label: labels[i],
              icon: Transform.scale(scale: _iconScale(i), child: icons[i]),
              selected: i == selectedTab,
              shown: (weight * (1 - fold)).clamp(0.0, 1.0),
              room: room,
              labelColor: onPill,
              onTap: () => _tapped(() {
                _splashPill();
                widget.onSelected(tabs[i]);
              }),
              onLongPress: tabs[i] == DockTab.profile
                  ? widget.onProfileLongPress
                  : null,
            ),
          );
        }

        return SizedBox(
          key: const ValueKey('pillDock'),
          width: rowWidth + _padH * 2,
          height: _height + _modesHeight * grow,
          child: FakeFrost(
            borderRadius: BorderRadius.circular(_height / 2),
            opacity: 0.55,
            blur: true,
            blurSigma: 10,
            child: Material(
              type: MaterialType.transparency,
              child: Stack(
                children: [
                  // Fixed just above the tabs and cut off by the bar, so
                  // growing uncovers the names instead of sliding them over
                  // the tabs.
                  if (modes != null)
                    Positioned(
                      left: _padH,
                      right: _padH,
                      bottom: _height,
                      height: _modesHeight,
                      child: Opacity(
                        opacity: grow.clamp(0.0, 1.0),
                        child: modes,
                      ),
                    ),
                  Positioned(
                    left: _padH,
                    right: _padH,
                    bottom: _padV,
                    height: _height - _padV * 2,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: (d) =>
                          _slide(d.localPosition, rowWidth),
                      onHorizontalDragUpdate: (d) =>
                          _slide(d.localPosition, rowWidth),
                      onHorizontalDragEnd: (_) => _slideEnd(),
                      onHorizontalDragCancel: _slideCancel,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          PositionedDirectional(
                            start: pillStart + (pill - drawn) / 2 + _leanNow,
                            top: (_height - _padV * 2 - _pillHeight) / 2,
                            height: _pillHeight,
                            width: drawn,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: pillColor,
                                borderRadius: BorderRadius.circular(
                                  _pillHeight / 2,
                                ),
                              ),
                              child: CustomPaint(
                                key: const ValueKey('pillSplash'),
                                painter: _PillSplash(
                                  _splash,
                                  Directionality.of(context),
                                ),
                              ),
                            ),
                          ),
                          ...cells,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _modesRow(
    BuildContext context,
    (ContentMode, StreamKind) mode,
    Duration duration,
  ) => Row(
    children: [
      for (final choice in modeChoices)
        Expanded(
          child: Semantics(
            container: true,
            button: true,
            selected: _isMode(choice, mode),
            label: choice.label(context),
            child: _PillInk(
              inset: _modeInset,
              onTap: () => _tapped(
                () => widget.onModeSelected?.call(choice.mode, choice.kind),
              ),
              // Drawn 36 tall, but the whole strip takes the tap.
              child: Padding(
                padding: _modeInset,
                child: AnimatedContainer(
                  duration: duration,
                  alignment: Alignment.center,
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(
                      alpha: _isMode(choice, mode) ? 0.14 : 0,
                    ),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: ExcludeSemantics(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        choice.label(context),
                        maxLines: 1,
                        style: _labelStyle(context).copyWith(
                          fontSize: 13,
                          color: AppColors.textPrimary.withValues(
                            alpha: _isMode(choice, mode) ? 1 : 0.78,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}

/// The mode button, turning into the ✕ in place.
class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.open,
    required this.glyph,
    required this.color,
    required this.duration,
    required this.onTap,
  });

  final bool open;
  final DockGlyph glyph;
  final Color color;
  final Duration duration;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    key: const ValueKey('pillMode'),
    container: true,
    button: true,
    label: open
        ? MaterialLocalizations.of(context).closeButtonLabel
        : context.l10n.changeContentMode,
    child: _PillInk(
      onTap: onTap,
      child: Center(
        child: AnimatedContainer(
          duration: duration,
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.white.withValues(alpha: open ? 0.14 : 0),
          ),
          child: AnimatedSwitcher(
            duration: duration * 0.6,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: RotationTransition(
                turns: Tween(begin: 0.25, end: 0.0).animate(animation),
                child: child,
              ),
            ),
            child: open
                ? Icon(
                    Icons.close_rounded,
                    key: const ValueKey('close'),
                    size: 20,
                    color: AppColors.textPrimary,
                  )
                : DockIcon(glyph, key: ValueKey(glyph), color: color, size: 24),
          ),
        ),
      ),
    ),
  );
}

class _TabCell extends StatelessWidget {
  const _TabCell({
    required this.label,
    required this.icon,
    required this.selected,
    required this.shown,
    required this.room,
    required this.labelColor,
    required this.onTap,
    required this.onLongPress,
  });

  final String label;
  final Widget icon;
  final bool selected;

  /// How much of the name is uncovered, 0 to 1, out of [room].
  final double shown;
  final double room;
  final Color labelColor;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    selected: selected,
    label: label,
    child: _PillInk(
      splash: false,
      onTap: onTap,
      onLongPress: onLongPress,
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox.square(
              dimension: _icon,
              child: Center(child: icon),
            ),
            ClipRect(
              child: SizedBox(
                width: room * shown,
                child: Opacity(
                  opacity: shown,
                  // Laid out at full width and clipped, so the name is
                  // uncovered as the pill opens instead of being squeezed.
                  child: OverflowBox(
                    alignment: AlignmentDirectional.centerStart,
                    minWidth: 0,
                    maxWidth: math.max(room, _gap + 1),
                    child: Padding(
                      padding: const EdgeInsetsDirectional.only(start: _gap),
                      child: ExcludeSemantics(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            style: _labelStyle(
                              context,
                            ).copyWith(color: labelColor),
                          ),
                        ),
                      ),
                    ),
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
