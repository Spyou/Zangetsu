import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import 'tv_keys.dart';
import 'tv_route_pop_guard.dart';

/// Visual style of the D-pad focus highlight.
enum TvFocusVariant {
  /// White outline + translucent tint box — the default focus for buttons, rows and
  /// tiles that don't opt into another variant. Premium, no accent glow.
  box,

  /// White rounded pill — nav items, action buttons, menu rows. Pair with
  /// [TvFocusable.builder] so the child recolours its icon/text to black
  /// while focused.
  pill,

  /// Accent border + translucent accent fill — settings / provider-style list
  /// rows (matches the Providers source row halo). Text stays light; no invert.
  row,

  /// Poster "float" — scale up + lift + a deep drop shadow and a white
  /// outline painted *outside* the child (so opaque / stadium fills don't
  /// cover the ring). For posters, tiles, chips and cards.
  float,

  /// No focus highlight.
  none,
}

/// Wraps any tappable so it is D-pad focusable on TV: highlights while focused,
/// scrolls itself into view, and invokes [onTap] on OK/Enter/center. Use
/// everywhere on TV layouts instead of a bare GestureDetector/InkWell.
///
/// When [onLongPress] is set, OK is held to distinguish tap vs long-press
/// (remote KeyDown is no longer treated as an instant tap). Buttons without
/// a long-press handler stay immediate on KeyDown, unless [waitForKeyUp] is
/// true (use that when onTap pushes a route whose first child is autofocused).
class TvFocusable extends StatefulWidget {
  const TvFocusable({
    super.key,
    this.child,
    this.builder,
    required this.onTap,
    this.onLongPress,
    this.waitForKeyUp = false,
    this.requireKeyDown = false,
    this.autofocus = false,
    this.scale = 1.08,
    this.focusLabel,
    this.foregroundHighlight = false,
    this.variant = TvFocusVariant.box,
    this.focusNode,
    this.semanticLabel,
    this.isButton = true,
    this.borderRadius = 10,
    this.focusScrollAlignment = 0.5,
    this.focusScrollCurve = Curves.ease,
    this.focusScrollDuration = const Duration(milliseconds: 200),
    this.focusScrollEdgeMargin,
  }) : assert(
         child != null || builder != null,
         'TvFocusable needs either child or builder',
       );

  /// Optional external focus node, so a parent can programmatically move focus
  /// here (e.g. land on the current page's nav item when entering the rail).
  final FocusNode? focusNode;

  /// Static child. Ignored when [builder] is supplied.
  final Widget? child;

  /// Focus-aware child builder. Gets whether this is focused, so callers can
  /// recolour content for the white [TvFocusVariant.pill].
  final Widget Function(bool focused)? builder;

  final VoidCallback onTap;

  /// Optional long-press. On the remote this is a held OK/Select (same
  /// timeout as a touch long-press). Null keeps the snappy KeyDown tap.
  final VoidCallback? onLongPress;

  /// If true, OK activates on KeyUp even without [onLongPress]. Needed when
  /// [onTap] pushes a screen that autofocuses another [TvFocusable] — otherwise
  /// KeyDown opens the route and KeyUp activates the new first item.
  final bool waitForKeyUp;

  /// Accept a remote release only if this control received the press as well.
  /// Use for controls that gain focus while the opening OK is still held.
  /// Touch and accessibility clicks remain independent of remote key state.
  final bool requireKeyDown;

  final bool autofocus;
  final double scale;

  /// Paint the focus box OVER the child instead of behind it (box variant only).
  final bool foregroundHighlight;

  /// Optional caption drawn BELOW the child that pops into a chip while focused
  /// (box variant). Prefer showing a real title now — kept for compatibility.
  final String? focusLabel;

  final TvFocusVariant variant;

  /// Accessible name for TalkBack. Null means no name yet (fine — call sites
  /// add these incrementally).
  final String? semanticLabel;

  /// Whether this reads as a "button" to TalkBack. Almost everything wrapped
  /// in TvFocusable is tap-to-activate, so this defaults on.
  final bool isButton;

  /// Corner radius of the focus chrome. Match the child's decoration so the
  /// outline hugs stadium pills, rounded chips, and poster tiles alike.
  /// Defaults to 10 (poster / card language).
  final double borderRadius;

  /// Where this control lands in its scroll viewport when focused.
  final double focusScrollAlignment;

  /// Curve of the scroll that brings this control into view. A fast-start
  /// curve (e.g. [Curves.easeOutCubic]) keeps quick repeated presses gliding
  /// instead of easing in again on every step.
  final Curve focusScrollCurve;

  /// Duration of the scroll that brings this control into view.
  final Duration focusScrollDuration;

  /// When set, a horizontal row only scrolls once this control comes within
  /// this many pixels of either edge (so focus walks across what is on
  /// screen and the row slides at the edges), while vertical scroll views
  /// still use [focusScrollAlignment]. Null keeps the plain reveal on both
  /// axes.
  final double? focusScrollEdgeMargin;

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable> {
  bool _focused = false;
  int _lastActivateMs = 0;
  Timer? _longPressTimer;
  bool _okHeld = false;
  bool _longPressFired = false;

  @override
  void dispose() {
    _cancelLongPressTimer();
    super.dispose();
  }

  void _cancelLongPressTimer() {
    _longPressTimer?.cancel();
    _longPressTimer = null;
  }

  // Single activation path for both the D-pad OK key and the accessibility
  // "click" (Semantics.onTap), deduped within a short window so a press that
  // arrives on both channels only fires onTap once.
  void _activate() {
    if (TvRoutePopGuard.suppressActivate) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastActivateMs < 250) return;
    _lastActivateMs = now;
    widget.onTap();
  }

  void _fireLongPress() {
    final cb = widget.onLongPress;
    if (cb == null) return;
    cb();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // Deliberately NOT gated on accessibleNavigation. Fire TV reports that flag
    // true after returning from the native player even with no screen reader
    // running, and the old gate dead-keyed OK on everything (nothing was left
    // to fire the Semantics.onTap fallback). _activate dedupes if a real screen
    // reader delivers the click on both channels.
    if (!okKeys.contains(event.logicalKey)) return KeyEventResult.ignored;

    final longPress = widget.onLongPress;
    final waitForUp =
        longPress != null || widget.waitForKeyUp || widget.requireKeyDown;

    if (event is KeyDownEvent) {
      if (!waitForUp) {
        _activate();
        return KeyEventResult.handled;
      }
      // Wait for hold vs release — KeyDown used to fire tap immediately, so a
      // held OK never had a chance to become a long-press.
      _okHeld = true;
      _longPressFired = false;
      _cancelLongPressTimer();
      if (longPress != null) {
        _longPressTimer = Timer(kLongPressTimeout, () {
          if (!mounted || !_okHeld) return;
          _longPressFired = true;
          _fireLongPress();
        });
      }
      return KeyEventResult.handled;
    }

    if (event is KeyRepeatEvent) {
      // Swallow repeats so they cannot be treated as extra taps. An ignored one
      // reaches the app's OK shortcut and taps whatever is focused: holding OK
      // on a card opened its menu and then pressed the menu's first button.
      return KeyEventResult.handled;
    }

    if (!waitForUp) return KeyEventResult.ignored;

    if (event is KeyUpEvent) {
      final receivedPress = _okHeld;
      _okHeld = false;
      _cancelLongPressTimer();
      // Focus can land here while OK is still down (a hold menu closed, or the
      // card it belonged to was removed); that release isn't a tap.
      if ((longPress != null || widget.requireKeyDown) && !receivedPress) {
        return KeyEventResult.handled;
      }
      if (!_longPressFired) _activate();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  Widget _content() => widget.builder?.call(_focused) ?? widget.child!;

  @override
  Widget build(BuildContext context) {
    Widget inner = _content();

    // Optional caption chip (box variant, legacy).
    final label = widget.focusLabel;
    if (label != null) {
      inner = Stack(
        children: [
          Positioned.fill(child: inner),
          Positioned(
            left: 6,
            right: 6,
            bottom: 6,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              padding: _focused
                  ? const EdgeInsets.symmetric(horizontal: 8, vertical: 3)
                  : EdgeInsets.zero,
              decoration: BoxDecoration(
                color: _focused ? Colors.white : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(
                  color: _focused ? Colors.black : Colors.white,
                  fontWeight: FontWeight.w600,
                  shadows: _focused
                      ? null
                      : const [Shadow(color: Colors.black, blurRadius: 4)],
                ),
              ),
            ),
          ),
        ],
      );
    }

    final Widget box;
    switch (widget.variant) {
      case TvFocusVariant.none:
        box = inner;
        break;
      case TvFocusVariant.box:
        // Premium neutral focus: a clean WHITE outline + a faint white fill and
        // a soft black shadow (no accent tint) — consistent with the float
        // variant used by posters.
        final bool useForeground =
            widget.foregroundHighlight || widget.scale == 1.0;
        box = AnimatedScale(
          scale: _focused ? widget.scale : 1.0,
          duration: const Duration(milliseconds: 120),
          child: DecoratedBox(
            position: useForeground
                ? DecorationPosition.foreground
                : DecorationPosition.background,
            decoration: BoxDecoration(
              color: _focused ? Colors.white.withValues(alpha: 0.08) : null,
              border: Border.all(
                color: _focused ? Colors.white : Colors.transparent,
                width: 2.5,
              ),
              borderRadius: BorderRadius.circular(widget.borderRadius),
              boxShadow: _focused
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.5),
                        blurRadius: 14,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : null,
            ),
            child: inner,
          ),
        );
      case TvFocusVariant.pill:
        // Honour [scale] so dense list rows can pass 1.0 (fill only) while the
        // nav rail keeps a light grow. Default widget.scale is 1.08; rail-style
        // call sites that want the classic pill bump pass ~1.04 explicitly.
        final pillScale = widget.scale == 1.08 ? 1.04 : widget.scale;
        box = AnimatedScale(
          scale: _focused ? pillScale : 1.0,
          duration: const Duration(milliseconds: 120),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            decoration: BoxDecoration(
              color: _focused ? Colors.white : Colors.transparent,
              borderRadius: BorderRadius.circular(14),
              boxShadow: _focused && pillScale > 1.0
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 22,
                        offset: const Offset(0, 8),
                      ),
                    ]
                  : null,
            ),
            child: inner,
          ),
        );
      case TvFocusVariant.row:
        // Providers-style halo as an overlay sibling (not foregroundDecoration
        // on an ancestor) so ListTile ink/Material assertions stay happy, while
        // opaque child surfaces still show the accent wash.
        box = ClipRRect(
          borderRadius: BorderRadius.circular(widget.borderRadius),
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              inner,
              if (_focused)
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: AppColors.accent.withValues(alpha: 0.10),
                        border: Border.all(
                          color: AppColors.accent.withValues(alpha: 0.55),
                          width: 2,
                        ),
                        borderRadius: BorderRadius.circular(
                          widget.borderRadius,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      case TvFocusVariant.float:
        // Premium focus: scale up + white outline OUTSIDE the child.
        // An inset foregroundDecoration is covered by opaque/stadium children
        // on the flat edges (only corner ticks remain). An outer ring needs
        // ancestors with Clip.none (ListViews / rounded cards) so scale and
        // the ring aren't shaved off. Radius matches [borderRadius] so the
        // ring hugs pills and posters alike (outer = child + outline width).
        const outline = 3.0;
        final radius = widget.borderRadius;
        box = AnimatedScale(
          scale: _focused ? widget.scale : 1.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOutCubic,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              if (_focused)
                Positioned(
                  left: -outline,
                  top: -outline,
                  right: -outline,
                  bottom: -outline,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(radius + outline),
                        border: Border.all(color: Colors.white, width: outline),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.6),
                            blurRadius: 22,
                            offset: const Offset(0, 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              inner,
            ],
          ),
        );
    }

    // MergeSemantics collapses the whole focusable into ONE accessibility node
    // so the label, button role and tap action land together on the node that
    // actually receives D-pad/TalkBack focus. Without it, the inner Focus +
    // GestureDetector form a separate, unlabeled node — the one TalkBack lands
    // on — so every nav item/button announced as "unlabeled". The visible label
    // Text is ExcludeSemantics'd at the call sites, so only [semanticLabel]
    // (or, when it's null, the child's own text) names the merged node.
    return MergeSemantics(
      child: Semantics(
        container: true,
        label: widget.semanticLabel,
        button: widget.isButton,
        focused: _focused,
        onTap: _activate,
        onLongPress: widget.onLongPress,
        // ActivateIntent lets non-key callers (the companion remote's select)
        // trigger the same deduped [_activate] as a remote OK press.
        child: Actions(
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _activate();
                return null;
              },
            ),
          },
          child: Focus(
            focusNode: widget.focusNode,
            // Only autofocus on the top route. Flutter's autofocus checks only
            // that the scope has no focused child, never whether a dialog or
            // sheet sits on top, so a late-mounting Home button used to take
            // D-pad focus away from a start-up prompt. isCurrentOf rebuilds
            // this when the route becomes current again; Focus then applies
            // the (still unused) autofocus.
            autofocus:
                widget.autofocus && (ModalRoute.isCurrentOf(context) ?? true),
            onKeyEvent: _onKey,
            onFocusChange: (f) {
              setState(() => _focused = f);
              if (f) {
                final margin = widget.focusScrollEdgeMargin;
                if (margin == null) {
                  Scrollable.ensureVisible(
                    context,
                    alignment: widget.focusScrollAlignment,
                    duration: widget.focusScrollDuration,
                    curve: widget.focusScrollCurve,
                  );
                } else {
                  tvRevealInRow(
                    context,
                    edgeMargin: margin,
                    verticalAlignment: widget.focusScrollAlignment,
                    duration: widget.focusScrollDuration,
                    curve: widget.focusScrollCurve,
                  );
                }
              } else {
                _okHeld = false;
                _cancelLongPressTimer();
              }
            },
            // Touch support: some Android TVs / TV boxes have a touchscreen. A
            // physical tap fires the same single, deduped action as the remote's
            // OK/Enter (via [_activate]). Remote-only TVs never emit touch events,
            // so this is completely inert there — the D-pad path is untouched. A
            // scroll drag beats the tap in the gesture arena, so lists still
            // scroll. excludeFromSemantics: the outer Semantics already exposes
            // the tap to TalkBack, so this must not add a second, unlabeled node.
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: _activate,
              onLongPress: widget.onLongPress,
              child: box,
            ),
          ),
        ),
      ),
    );
  }
}

/// Brings [context] into view inside a horizontal row nested in a vertical
/// page: the row scrolls only when the item is within [edgeMargin] pixels of
/// either edge (or off screen), and the page scrolls to put the row at
/// [verticalAlignment] (0 pins it to the top).
///
/// Used by TV rows whose focus should walk across the visible items instead
/// of sliding the whole row on every press.
void tvRevealInRow(
  BuildContext context, {
  required double edgeMargin,
  double verticalAlignment = 0.5,
  Duration duration = const Duration(milliseconds: 200),
  Curve curve = Curves.ease,
}) {
  final object = context.findRenderObject();
  if (object == null || !object.attached) return;
  final row = Scrollable.maybeOf(context, axis: Axis.horizontal);
  final viewport = RenderAbstractViewport.maybeOf(object);
  if (row != null && viewport != null) {
    final pos = row.position;
    final atStart = viewport.getOffsetToReveal(object, 0).offset;
    final atEnd = viewport.getOffsetToReveal(object, 1).offset;
    var target = pos.pixels;
    if (target > atStart - edgeMargin) target = atStart - edgeMargin;
    if (target < atEnd + edgeMargin) target = atEnd + edgeMargin;
    target = target.clamp(pos.minScrollExtent, pos.maxScrollExtent);
    if ((target - pos.pixels).abs() > 0.5) {
      pos.animateTo(target, duration: duration, curve: curve);
    }
  }
  // Reveal the ROW in the page, measured on the row's own box: measuring the
  // item would resolve against the row's horizontal viewport and land the
  // page at the wrong offset.
  final page = Scrollable.maybeOf(context, axis: Axis.vertical);
  final rowBox = row?.context.findRenderObject();
  page?.position.ensureVisible(
    rowBox != null && rowBox.attached ? rowBox : object,
    alignment: verticalAlignment,
    duration: duration,
    curve: curve,
  );
}
