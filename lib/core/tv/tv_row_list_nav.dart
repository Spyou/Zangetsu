import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Makes D-pad Up/Down inside [child] step to the next row of controls,
/// wherever on that row they sit.
///
/// Flutter's own Up/Down only looks straight above or below the focused
/// control. In lists whose rows put their buttons on different sides (a repo
/// header's Refresh/Remove on the left, each source's Install/Installed on
/// the right) that skipped every source row under a left-side button and
/// landed on the next repo header, so Install/Uninstall could not be reached.
class TvRowListNav extends StatelessWidget {
  const TvRowListNav({super.key, required this.child});

  /// The list whose controls Up/Down move between.
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKey,
    child: child,
  );

  /// Moves focus to the nearest control on the next row up or down; leaves
  /// the key to the default handling when this list has no such row (so Up
  /// from the first row still reaches the search field and tabs).
  static KeyEventResult _onKey(FocusNode scope, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    final up = event.logicalKey == LogicalKeyboardKey.arrowUp;
    if (!down && !up) return KeyEventResult.ignored;
    final current = FocusManager.instance.primaryFocus;
    if (current == null) return KeyEventResult.ignored;
    final from = current.rect;
    final others = [
      for (final n in scope.traversalDescendants)
        if (!identical(n, current) && n.canRequestFocus && n.context != null) n,
    ];
    // Controls entirely past the focused one in the pressed direction.
    final ahead = down
        ? [
            for (final n in others)
              if (n.rect.top >= from.bottom - 2) n,
          ]
        : [
            for (final n in others)
              if (n.rect.bottom <= from.top + 2) n,
          ];
    if (ahead.isEmpty) return KeyEventResult.ignored;
    // The nearest row: the closest control plus every control that
    // overlaps it vertically.
    final nearest = ahead.reduce(
      (a, b) => down
          ? (a.rect.top <= b.rect.top ? a : b)
          : (a.rect.bottom >= b.rect.bottom ? a : b),
    );
    final row = [
      for (final n in ahead)
        if (n.rect.top < nearest.rect.bottom &&
            n.rect.bottom > nearest.rect.top)
          n,
    ];
    // On that row, the control horizontally closest to the focused one.
    final x = from.center.dx;
    final target = row.reduce(
      (a, b) =>
          (a.rect.center.dx - x).abs() <= (b.rect.center.dx - x).abs() ? a : b,
    );
    target.requestFocus();
    return KeyEventResult.handled;
  }
}
