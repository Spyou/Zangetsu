import 'dart:async';

import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

/// A scroll controller for D-pad pages whose animated moves keep their speed
/// when a new one starts. A focused item scrolling itself into view asks for
/// an animated move; with quick presses each move used to restart from a
/// standstill with its own ease, so the page lurched. Here every move is a
/// spring that starts at the page's current speed and heads for the newest
/// target, so fast presses blend into one smooth glide.
class TvSmoothScrollController extends ScrollController {
  /// Creates the controller; [stiffness] sets how quickly a move settles.
  TvSmoothScrollController({this.stiffness = 150});

  /// Spring stiffness. 150 settles a move in about half a second.
  final double stiffness;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _TvSmoothScrollPosition(
    physics: physics,
    context: context,
    oldPosition: oldPosition,
    initialPixels: initialScrollOffset,
    stiffness: stiffness,
  );
}

/// The position behind [TvSmoothScrollController]: animated moves run as a
/// critically damped spring carrying over the current velocity.
class _TvSmoothScrollPosition extends ScrollPositionWithSingleContext {
  _TvSmoothScrollPosition({
    required super.physics,
    required super.context,
    super.oldPosition,
    super.initialPixels,
    required this.stiffness,
  });

  final double stiffness;

  @override
  Future<void> animateTo(
    double to, {
    required Duration duration,
    required Curve curve,
  }) {
    if (!hasContentDimensions || duration == Duration.zero) {
      jumpTo(to);
      return Future<void>.value();
    }
    final target = to.clamp(minScrollExtent, maxScrollExtent);
    if (nearEqual(target, pixels, physics.toleranceFor(this).distance)) {
      jumpTo(target);
      return Future<void>.value();
    }
    // The page's current speed, so a new target bends the motion instead of
    // stopping it.
    final current = activity;
    final velocity = current is BallisticScrollActivity
        ? current.velocity
        : 0.0;
    final spring = SpringDescription.withDampingRatio(
      mass: 1,
      stiffness: stiffness,
      ratio: 1,
    );
    final activityNow = _SpringScrollActivity(
      this,
      SpringSimulation(
        spring,
        pixels,
        target,
        velocity,
        tolerance: physics.toleranceFor(this),
      ),
      context.vsync,
      true,
    );
    beginActivity(activityNow);
    return activityNow.done;
  }
}

/// A spring move whose [done] completes when the move ends or is replaced.
class _SpringScrollActivity extends BallisticScrollActivity {
  _SpringScrollActivity(
    super.delegate,
    super.simulation,
    super.vsync,
    super.shouldIgnorePointer,
  );

  final Completer<void> _done = Completer<void>();

  /// Completes when this move finishes or another takes its place.
  Future<void> get done => _done.future;

  @override
  void dispose() {
    if (!_done.isCompleted) _done.complete();
    super.dispose();
  }
}
