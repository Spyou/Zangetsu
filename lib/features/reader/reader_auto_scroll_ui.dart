import 'package:flutter/material.dart';

import '../../core/reading/reader_prefs.dart';
import '../../core/theme/app_colors.dart';
import 'reader_auto_scroll.dart';
import 'reader_chrome.dart';
import '../../l10n/l10n.dart';

/// Small floating play/pause for auto-scroll: tap to pause or play, hold for
/// its settings, drag to move it.
///
/// Stays on the page until auto-scroll is turned off, through pauses and
/// chapter changes. Always solid, never glass: it sits over a moving page.
class ReaderAutoScrollButton extends StatefulWidget {
  const ReaderAutoScrollButton({
    super.key,
    required this.autoScroll,
    required this.onToggle,
    required this.onSettings,
    required this.initialX,
    required this.initialY,
    required this.onMoved,
    this.barsVisible = false,
  });

  final ReaderAutoScroll autoScroll;

  final VoidCallback onToggle;
  final VoidCallback onSettings;

  /// Position as a fraction of the screen, 0–1 on each axis.
  final double initialX;
  final double initialY;
  final void Function(double x, double y) onMoved;

  /// Moves it up out of the way of the bottom buttons while they show.
  final bool barsVisible;

  @override
  State<ReaderAutoScrollButton> createState() => _ReaderAutoScrollButtonState();
}

class _ReaderAutoScrollButtonState extends State<ReaderAutoScrollButton> {
  static const double _size = 46;

  late double _x = widget.initialX;
  late double _y = widget.initialY;
  bool _dragging = false;

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    // Kept in fractions but positioned in pixels, clamped so the button can
    // never be dragged under the status bar or off an edge and stranded.
    final maxLeft = (screen.width - _size).clamp(0.0, double.infinity);
    final minTop = MediaQuery.paddingOf(context).top + 8;
    final bars = widget.barsVisible
        ? MediaQuery.paddingOf(context).bottom +
              ReaderBottomControls.height +
              14
        : 0.0;
    final maxTop = (screen.height - _size - bars).clamp(
      minTop,
      double.infinity,
    );
    final left = (_x * screen.width).clamp(0.0, maxLeft);
    final top = (_y * screen.height).clamp(minTop, maxTop);

    // Always Positioned, even when hidden. A Stack sizes to its largest
    // non-positioned child, and everything else here is positioned — a bare
    // SizedBox.shrink() collapsed the whole reader to 0x0.
    return AnimatedPositioned(
      duration: _dragging ? Duration.zero : const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
      left: left,
      top: top,
      child: ValueListenableBuilder<bool>(
        valueListenable: widget.autoScroll.running,
        builder: (context, running, _) {
          if (!running) return const SizedBox.shrink();
          return ValueListenableBuilder<bool>(
            valueListenable: widget.autoScroll.paused,
            builder: (context, paused, _) => Semantics(
              button: true,
              label: widget.autoScroll.held
                  ? context.l10n.readerResumeAutoScroll
                  : context.l10n.readerPauseAutoScroll,
              onLongPressHint: context.l10n.autoScrollSettings,
              child: GestureDetector(
                // Both on one detector so a press either taps or drags — the
                // gesture arena sorts out which, and a drag never fires the tap.
                onTap: widget.onToggle,
                onLongPress: widget.onSettings,
                onPanStart: (_) => setState(() => _dragging = true),
                onPanUpdate: (d) {
                  setState(() {
                    _x = ((left + d.delta.dx) / screen.width).clamp(0.0, 1.0);
                    _y = ((top + d.delta.dy) / screen.height).clamp(0.0, 1.0);
                  });
                },
                onPanEnd: (_) {
                  setState(() => _dragging = false);
                  widget.onMoved(_x, _y);
                },
                child: Opacity(
                  // Faint at rest: unlike the chrome pills this sits over the
                  // page for the whole run. Firmer while you're moving it.
                  opacity: _dragging || widget.autoScroll.held ? 0.9 : 0.6,
                  child: SizedBox(
                    width: _size,
                    height: _size,
                    child: ReaderPillSurface(
                      radius: _size / 2,
                      child: Center(
                        child: Icon(
                          // Only a real pause changes it. A finger on the page
                          // also pauses, and would make it flicker.
                          widget.autoScroll.held
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          size: 22,
                          color: AppColors.accent,
                        ),
                      ),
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
}

/// The auto-scroll controls, as their own sheet rather than a row crammed into
/// the bottom pill: enable, speed, and whether to keep the floating button.
class ReaderAutoScrollSheet extends StatefulWidget {
  const ReaderAutoScrollSheet({
    super.key,
    required this.running,
    this.held = false,
    required this.speed,
    required this.showButton,
    required this.onToggle,
    required this.onSpeed,
    required this.onShowButton,
  });

  final bool running;

  /// Paused until someone presses play. With the floating button hidden this
  /// switch is the only play there is, so it shows off, ready to turn on.
  final bool held;
  final double speed;
  final bool showButton;
  final ValueChanged<bool> onToggle;
  final ValueChanged<double> onSpeed;
  final ValueChanged<bool> onShowButton;

  @override
  State<ReaderAutoScrollSheet> createState() => _ReaderAutoScrollSheetState();
}

class _ReaderAutoScrollSheetState extends State<ReaderAutoScrollSheet> {
  late bool _running = widget.running;
  late bool _held = widget.held;
  late double _speed = widget.speed;
  late bool _showButton = widget.showButton;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return readerSheetBody(
      context: context,
      title: l.autoScroll,
      subtitle: l.readerAutoScrollPreview,
      children: [
        const SizedBox(height: 14),
        readerSheetGroup([
          readerSwitchRow(
            icon: Icons.play_circle_outline_rounded,
            label: l.autoScroll,
            value: _running && !(_held && !_showButton),
            onChanged: (v) {
              setState(() {
                _running = v;
                _held = false;
              });
              widget.onToggle(v);
              // Starting it and leaving the sheet over the page would hide
              // the thing you just asked to watch.
              if (v) Navigator.of(context).maybePop();
            },
          ),
          readerSliderRow(
            icon: Icons.speed_rounded,
            label: l.speed,
            value: _speed,
            min: 1,
            max: 10,
            divisions: 9,
            format: (v) => v.round().toString(),
            onChanged: (v) {
              setState(() => _speed = v);
              widget.onSpeed(v);
            },
          ),
          readerSwitchRow(
            icon: Icons.smart_button_rounded,
            label: l.floatingButton,
            subtitle: l.readerFloatingButtonHint,
            value: _showButton,
            onChanged: (v) {
              setState(() => _showButton = v);
              widget.onShowButton(v);
            },
          ),
        ]),
      ],
    );
  }
}

/// Opens the auto-scroll settings with the page scrolling behind it as a
/// preview, then puts the page back. [onRun] is told afterwards, so starting
/// it starts from where the reader was.
Future<void> showReaderAutoScrollSheet(
  BuildContext context, {
  required ReaderAutoScroll autoScroll,
  required ReaderPrefs prefs,
  required VoidCallback beginPreview,
  required ValueChanged<bool> onRun,
  required VoidCallback onButtonChanged,
}) async {
  bool? wanted;
  autoScroll.speed = prefs.autoScrollSpeed;
  beginPreview();
  try {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.transparent, // the preview is the point
      isScrollControlled: true,
      builder: (_) => ReaderAutoScrollSheet(
        running: autoScroll.running.value,
        held: autoScroll.held,
        speed: prefs.autoScrollSpeed,
        showButton: prefs.autoScrollButton,
        onToggle: (v) => wanted = v,
        onSpeed: (v) {
          prefs.setAutoScrollSpeed(v);
          autoScroll.speed = v;
        },
        onShowButton: (v) {
          prefs.setAutoScrollButton(v);
          onButtonChanged();
        },
      ),
    );
  } finally {
    if (context.mounted) autoScroll.endPreview();
  }
  if (context.mounted && wanted != null) onRun(wanted!);
}
