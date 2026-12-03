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
/// player's Info panel, kept up to date from the remote's state.
class RemoteInfoSheet extends StatelessWidget {
  /// Creates the sheet body; use [show] to open it.
  const RemoteInfoSheet({super.key, required this.playback});

  /// The remote's latest TV state.
  final ValueListenable<Map<String, dynamic>> playback;

  /// Opens the sheet over [context].
  static Future<void> show(
    BuildContext context, {
    required ValueListenable<Map<String, dynamic>> playback,
  }) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: RemotePickerSheet.background,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => RemoteInfoSheet(playback: playback),
  );

  /// Heading plus one glass row per Info entry, at most 70% of the screen.
  @override
  Widget build(BuildContext context) {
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
