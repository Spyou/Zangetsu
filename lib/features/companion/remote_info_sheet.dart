import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/theme/app_text.dart';
import 'remote_picker_sheet.dart';

/// The rows of the TV player's Info panel in a remote state snapshot
/// (`info`: a list of `{label, value}`), in order; empty when the TV sends
/// none.
List<({String label, String value})> remoteInfoRows(
  Map<String, dynamic> state,
) {
  final raw = state['info'];
  if (raw is! List) return const [];
  return [
    for (final row in raw)
      if (row is Map && row['label'] is String && row['value'] is String)
        (label: row['label'] as String, value: row['value'] as String),
  ];
}

/// Quick Info sheet on the phone remote: what the TV is playing (provider,
/// server, Sub/Dub, quality and stream details), the same rows as the TV
/// player's Info panel, kept up to date from the remote's state. Scrolling it
/// scrolls the TV's Info panel along, and closing it closes the TV's too.
class RemoteInfoSheet extends StatefulWidget {
  /// Creates the sheet body; use [show] to open it.
  const RemoteInfoSheet({super.key, required this.playback, this.onScroll});

  /// The remote's latest TV state.
  final ValueListenable<Map<String, dynamic>> playback;

  /// Called with how far down the list is (0 top, 1 bottom) as it scrolls.
  final ValueChanged<double>? onScroll;

  /// Opens the sheet over [context]. [onScroll] follows the list's scroll
  /// position and [onClose] runs once the sheet is closed.
  static Future<void> show(
    BuildContext context, {
    required ValueListenable<Map<String, dynamic>> playback,
    ValueChanged<double>? onScroll,
    VoidCallback? onClose,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: RemotePickerSheet.background,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => RemoteInfoSheet(playback: playback, onScroll: onScroll),
    );
    onClose?.call();
  }

  @override
  State<RemoteInfoSheet> createState() => _RemoteInfoSheetState();
}

class _RemoteInfoSheetState extends State<RemoteInfoSheet> {
  final _scroll = ScrollController();

  /// Sends the scroll position at most every 80 ms while the list moves, and
  /// once more where it stops, so the TV follows without a flood of requests.
  Timer? _throttle;
  double? _lastSent;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScrolled);
  }

  @override
  void dispose() {
    _throttle?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _onScrolled() {
    if (widget.onScroll == null || _throttle != null) return;
    _send();
    _throttle = Timer(const Duration(milliseconds: 80), () {
      _throttle = null;
      _send();
    });
  }

  void _send() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final fraction = p.maxScrollExtent <= 0
        ? 0.0
        : (p.pixels / p.maxScrollExtent).clamp(0.0, 1.0);
    if (fraction == _lastSent) return;
    _lastSent = fraction;
    widget.onScroll?.call(fraction);
  }

  /// Heading plus one glass row per Info entry, at most 70% of the screen.
  @override
  Widget build(BuildContext context) {
    final playback = widget.playback;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .7,
        ),
        child: ValueListenableBuilder<Map<String, dynamic>>(
          valueListenable: playback,
          builder: (context, state, _) {
            final rows = remoteInfoRows(state);
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 12),
                  child: Text(
                    'Info',
                    textAlign: TextAlign.center,
                    style: AppText.headline.copyWith(color: Colors.white),
                  ),
                ),
                if (rows.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                    child: Text(
                      'Start a video on the TV to see its details.',
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(color: Colors.white54),
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      controller: _scroll,
                      shrinkWrap: true,
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                      children: [
                        Container(
                          decoration: BoxDecoration(
                            color: const Color(0x17FFFFFF),
                            border: Border.all(color: const Color(0x12FFFFFF)),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Column(
                            children: [
                              for (final row in rows)
                                _InfoRow(label: row.label, value: row.value),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// One Info entry: the name on the left, the value on the right.
class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: AppText.body.copyWith(color: Colors.white60),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: Text(
              value,
              textAlign: TextAlign.end,
              style: AppText.body.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
