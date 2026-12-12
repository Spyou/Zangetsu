part of 'manga_reader_screen.dart';

/// Mihon-style page pill ("08/26"), floating bottom-centre. Appears on every
/// page turn in both modes and fades 1.5s after the last one. Listens to the
/// index notifier itself so page turns never rebuild the reader, and stays
/// hidden while the chrome (which carries its own counter) is up.
class _ScrollPagePill extends StatefulWidget {
  const _ScrollPagePill({
    super.key,
    required this.pageIndex,
    required this.activity,
    required this.total,
    required this.visible,
  });

  final ValueListenable<int> pageIndex;

  /// Bumped every scroll frame — wakes the pill while scrolling.
  final ValueListenable<int> activity;
  final int total;
  final bool visible;

  @override
  State<_ScrollPagePill> createState() => _ScrollPagePillState();
}

class _ScrollPagePillState extends State<_ScrollPagePill> {
  bool _show = false;
  Timer? _hideTimer;
  int? _lastSeen;

  @override
  void initState() {
    super.initState();
    _lastSeen = widget.pageIndex.value;
    widget.pageIndex.addListener(_onPage);
    widget.activity.addListener(_poke);
  }

  @override
  void didUpdateWidget(_ScrollPagePill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.pageIndex, widget.pageIndex)) {
      oldWidget.pageIndex.removeListener(_onPage);
      widget.pageIndex.addListener(_onPage);
    }
    if (!identical(oldWidget.activity, widget.activity)) {
      oldWidget.activity.removeListener(_poke);
      widget.activity.addListener(_poke);
    }
  }

  void _onPage() {
    if (_lastSeen == widget.pageIndex.value) return;
    _lastSeen = widget.pageIndex.value;
    _poke();
  }

  /// Show (or keep shown) and restart the 1.5s fade-out timer.
  void _poke() {
    _hideTimer?.cancel();
    if (mounted && !_show) setState(() => _show = true);
    if (!mounted) return;
    _hideTimer = Timer(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _show = false);
    });
  }

  @override
  void dispose() {
    widget.pageIndex.removeListener(_onPage);
    widget.activity.removeListener(_poke);
    _hideTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.total;
    final show = _show && widget.visible && total > 0;
    return Positioned(
      left: 0,
      right: 0,
      bottom: 36,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: show ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 250),
          child: Center(
            child: ValueListenableBuilder<int>(
              valueListenable: widget.pageIndex,
              builder: (context, index, _) {
                final width = math.max(2, total.toString().length);
                final cur = (index + 1).toString().padLeft(width, '0');
                final tot = total.toString().padLeft(width, '0');
                return Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    '$cur/$tot',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
