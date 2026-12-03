import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_text.dart';
import 'remote_picker_sheet.dart';

/// The TV Search page's Filters & Genres as the phone remote shows them:
/// the `filters` object (`{count, groups}`) inside the TV's `searchSource`
/// state, or null when the TV offers none.
Map<String, dynamic>? remoteSearchFilters(Map<String, dynamic> state) {
  final source = state['searchSource'];
  if (source is! Map) return null;
  final filters = source['filters'];
  return filters is Map ? Map<String, dynamic>.from(filters) : null;
}

/// Phone bottom sheet with the TV search's Filters & Genres as chip rows.
///
/// Every tap is sent to the TV, which applies it and answers with the
/// updated filters; picked chips are filled white with a tick. The sheet
/// also follows the remote's existing state updates (no polling of its
/// own), so a change made on the TV shows here too.
class RemoteFiltersSheet extends StatefulWidget {
  /// Sheet over [playback]; [send] flips a choice on the TV (`key`, `value`;
  /// key `clear` resets everything) and returns the TV's reply.
  const RemoteFiltersSheet({
    super.key,
    required this.playback,
    required this.send,
  });

  /// The remote's latest TV state.
  final ValueListenable<Map<String, dynamic>> playback;

  /// Sends one filter change to the TV.
  final Future<Map<String, dynamic>> Function(String key, String value) send;

  /// Opens the sheet.
  static Future<void> show(
    BuildContext context, {
    required ValueListenable<Map<String, dynamic>> playback,
    required Future<Map<String, dynamic>> Function(String key, String value)
    send,
  }) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: RemotePickerSheet.background,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => RemoteFiltersSheet(playback: playback, send: send),
  );

  @override
  State<RemoteFiltersSheet> createState() => _RemoteFiltersSheetState();
}

/// Holds the last filters the TV reported.
class _RemoteFiltersSheetState extends State<RemoteFiltersSheet> {
  /// Filters on screen; null until the TV reports some.
  Map<String, dynamic>? _filters;

  /// Reads the current state and starts following updates.
  @override
  void initState() {
    super.initState();
    _filters = remoteSearchFilters(widget.playback.value);
    widget.playback.addListener(_onPlayback);
  }

  /// Stops following updates.
  @override
  void dispose() {
    widget.playback.removeListener(_onPlayback);
    super.dispose();
  }

  /// Takes newer filters from a state update; a state without them (a
  /// missed reply, the remote pausing) keeps the last ones.
  void _onPlayback() {
    final next = remoteSearchFilters(widget.playback.value);
    // Nested maps never compare equal, so compare their JSON text.
    if (next == null || jsonEncode(next) == jsonEncode(_filters)) return;
    setState(() => _filters = next);
  }

  /// Sends a change and shows the filters the TV answers with.
  Future<void> _send(String key, String value) async {
    HapticFeedback.selectionClick();
    final reply = await widget.send(key, value);
    if (!mounted) return;
    final next = remoteSearchFilters(reply);
    // The remote answers {} when the TV refused or did not answer; say so
    // here, since its own error banner is hidden behind this sheet.
    setState(() {
      _failed = reply.isEmpty;
      if (next != null) _filters = next;
    });
  }

  /// True after the TV refused the last change.
  bool _failed = false;

  /// Heading with Clear, then one titled chip row per filter group.
  @override
  Widget build(BuildContext context) {
    final filters = _filters;
    final groups = [
      for (final g in (filters?['groups'] as List? ?? const []))
        if (g is Map) g,
    ];
    final count = filters?['count'] is num
        ? (filters!['count'] as num).toInt()
        : 0;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .8,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      count > 0
                          ? 'Filters & Genres · $count'
                          : 'Filters & Genres',
                      style: AppText.headline.copyWith(color: Colors.white),
                    ),
                  ),
                  if (count > 0)
                    TextButton(
                      onPressed: () => _send('clear', ''),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white70,
                      ),
                      child: const Text('Clear all'),
                    ),
                ],
              ),
            ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Text(
                  "Couldn't change that on the TV. Try again.",
                  style: AppText.caption.copyWith(color: Colors.white70),
                ),
              ),
            if (groups.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                child: Text(
                  'Open Search on the TV to pick filters.',
                  style: AppText.body.copyWith(color: Colors.white54),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
                  itemCount: groups.length,
                  itemBuilder: (context, i) =>
                      _group(groups[i].cast<String, dynamic>()),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// One filter group: its title and its choices as wrapping chips.
  Widget _group(Map<String, dynamic> group) {
    final key = group['key'];
    final choices = [
      for (final c in (group['choices'] as List? ?? const []))
        if (c is Map && c['id'] is String) c,
    ];
    if (key is! String || choices.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${group['title'] ?? key}',
            style: AppText.caption.copyWith(
              color: Colors.white60,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final c in choices)
                _Chip(
                  label: '${c['label'] ?? c['id']}',
                  on: c['on'] == true,
                  onTap: () => _send(key, c['id'] as String),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// A rounded glass chip; a picked one is filled white with a tick.
class _Chip extends StatelessWidget {
  /// Chip showing [label], filled when [on].
  const _Chip({required this.label, required this.on, required this.onTap});

  /// Text on the chip.
  final String label;

  /// Whether the choice is picked on the TV.
  final bool on;

  /// Sends the change.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = on ? const Color(0xFF0B0B0F) : Colors.white;
    return Semantics(
      selected: on,
      button: true,
      child: Material(
        color: on ? Colors.white : const Color(0x17FFFFFF),
        shape: StadiumBorder(
          side: BorderSide(color: on ? Colors.white : const Color(0x12FFFFFF)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (on) ...[
                  Icon(Icons.check_rounded, size: 16, color: ink),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: AppText.body.copyWith(
                    color: ink,
                    fontSize: 14,
                    fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
