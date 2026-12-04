import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/tv/tv_marquee_text.dart';
import '../../core/theme/app_text.dart';

/// One row of a [RemotePickerSheet]: its text and an optional short tag
/// (e.g. `SUB` / `DUB`) drawn beside it.
@immutable
class RemotePickerItem {
  /// Creates a row showing [label] and, when set, the small [tag].
  const RemotePickerItem(this.label, {this.tag});

  /// Visible row text.
  final String label;

  /// Short tag drawn after the label, or null for none.
  final String? tag;

  /// Rows are equal when they would draw the same, so live updates that
  /// change nothing visible do not rebuild the list.
  @override
  bool operator ==(Object other) =>
      other is RemotePickerItem && other.label == label && other.tag == tag;

  /// Hash matching [operator ==].
  @override
  int get hashCode => Object.hash(label, tag);
}

/// The rows of a picker built from one TV state snapshot, and which row is
/// the one in use on the TV (-1 when unknown).
@immutable
class RemotePickerData {
  /// Creates picker rows [items] with [selected] marked.
  const RemotePickerData(this.items, this.selected);

  /// Rows in display order.
  final List<RemotePickerItem> items;

  /// Index into [items] of the row in use, or -1.
  final int selected;

  /// Whether [other] would draw exactly the same list.
  bool sameAs(RemotePickerData other) =>
      selected == other.selected && listEquals(items, other.items);
}

/// What the user picked: the row [index] and the TV [state] the list was
/// built from, so the caller maps the index against the same snapshot.
typedef RemotePick = ({int index, Map<String, dynamic> state});

/// Dark bottom sheet listing episodes, sources or tracks as glass pill rows,
/// with the one playing on the TV filled white and scrolled into view.
///
/// It follows the remote's existing state updates through [playback] (no
/// polling of its own) and only rebuilds when the visible rows change.
class RemotePickerSheet extends StatefulWidget {
  /// Creates the sheet body; use [show] to open it.
  const RemotePickerSheet({
    super.key,
    required this.title,
    required this.playback,
    required this.build,
    this.onSettings,
  });

  /// Heading shown above the rows.
  final String title;

  /// The remote's latest TV state.
  final ValueListenable<Map<String, dynamic>> playback;

  /// Turns a TV state snapshot into rows.
  final RemotePickerData Function(Map<String, dynamic> state) build;

  /// When set, a gear in the heading closes the sheet and calls this.
  final VoidCallback? onSettings;

  /// Sheet and page background.
  static const background = Color(0xFF0B0B0F);

  /// Height of one row, including the gap below it.
  static const rowExtent = 52.0;

  /// Opens the sheet and completes with the pick, or null when dismissed.
  static Future<RemotePick?> show(
    BuildContext context, {
    required String title,
    required ValueListenable<Map<String, dynamic>> playback,
    required RemotePickerData Function(Map<String, dynamic> state) build,
    VoidCallback? onSettings,
  }) => showModalBottomSheet<RemotePick>(
    context: context,
    backgroundColor: background,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => RemotePickerSheet(
      title: title,
      playback: playback,
      build: build,
      onSettings: onSettings,
    ),
  );

  @override
  State<RemotePickerSheet> createState() => _RemotePickerSheetState();
}

/// Keeps the last non-empty snapshot and its rows, and scrolls the row in
/// use into view once it is known.
class _RemotePickerSheetState extends State<RemotePickerSheet> {
  /// TV state the current rows were built from.
  late Map<String, dynamic> _state;

  /// Rows on screen.
  late RemotePickerData _data;

  /// Scrolls the list; jumped once to the row in use.
  final _scroll = ScrollController();

  /// Whether the row in use has been scrolled into view yet.
  bool _scrolled = false;

  /// Reads the current snapshot and starts following state updates.
  @override
  void initState() {
    super.initState();
    _state = widget.playback.value;
    _data = widget.build(_state);
    widget.playback.addListener(_onPlayback);
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  /// Stops following state updates.
  @override
  void dispose() {
    widget.playback.removeListener(_onPlayback);
    _scroll.dispose();
    super.dispose();
  }

  /// Rebuilds only when the TV's rows or row in use changed. An empty state
  /// (a missed reply, or the remote pausing) keeps the last list.
  void _onPlayback() {
    final state = widget.playback.value;
    if (state['active'] != true) return;
    final data = widget.build(state);
    _state = state;
    if (data.sameAs(_data)) return;
    setState(() => _data = data);
    if (!_scrolled) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
    }
  }

  /// Centres the row in use in the list, once.
  void _reveal() {
    if (_scrolled || !mounted || !_scroll.hasClients) return;
    final selected = _data.selected;
    if (selected < 0) return;
    _scrolled = true;
    final position = _scroll.position;
    final target =
        selected * RemotePickerSheet.rowExtent -
        (position.viewportDimension - RemotePickerSheet.rowExtent) / 2;
    _scroll.jumpTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
    );
  }

  /// Heading plus the pill rows, at most 70% of the screen tall.
  @override
  Widget build(BuildContext context) {
    final items = _data.items;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .7,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(56, 0, 8, 12),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      textAlign: TextAlign.center,
                      style: AppText.headline.copyWith(color: Colors.white),
                    ),
                  ),
                  SizedBox(
                    width: 48,
                    child: widget.onSettings == null
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.tune_rounded),
                            color: Colors.white70,
                            tooltip: 'TV player settings',
                            onPressed: () {
                              Navigator.pop(context);
                              widget.onSettings!();
                            },
                          ),
                  ),
                ],
              ),
            ),
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
                child: Text(
                  'Nothing to choose yet.',
                  style: AppText.body.copyWith(color: Colors.white54),
                ),
              )
            else
              Flexible(
                child: ListView.builder(
                  controller: _scroll,
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
                  itemExtent: RemotePickerSheet.rowExtent,
                  itemCount: items.length,
                  itemBuilder: (context, i) => _PickerRow(
                    item: items[i],
                    selected: i == _data.selected,
                    onTap: () {
                      HapticFeedback.selectionClick();
                      Navigator.pop<RemotePick>(context, (
                        index: i,
                        state: _state,
                      ));
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// A fully rounded glass row; the row in use is filled white with a tick.
class _PickerRow extends StatelessWidget {
  /// Creates a row for [item], filled when [selected].
  const _PickerRow({
    required this.item,
    required this.selected,
    required this.onTap,
  });

  /// What the row shows.
  final RemotePickerItem item;

  /// Whether this is the one in use on the TV.
  final bool selected;

  /// Called when the row is tapped.
  final VoidCallback onTap;

  /// Glass fill: white at 9%.
  static const _fill = Color(0x17FFFFFF);

  /// Glass edge: white at 7%.
  static const _edge = Color(0x12FFFFFF);

  /// Draws the pill with centred text, tag and tick.
  @override
  Widget build(BuildContext context) {
    final ink = selected ? const Color(0xFF0B0B0F) : Colors.white;
    final tag = item.tag;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? Colors.white : _fill,
          shape: StadiumBorder(
            side: BorderSide(color: selected ? Colors.white : _edge),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (selected) ...[
                    Icon(Icons.check_rounded, size: 18, color: ink),
                    const SizedBox(width: 8),
                  ],
                  // Long names (episode titles) scroll sideways instead of
                  // being cut off.
                  Flexible(
                    child: TvMarqueeText(
                      item.label,
                      style: AppText.body.copyWith(
                        color: ink,
                        fontWeight: selected
                            ? FontWeight.w600
                            : FontWeight.w500,
                      ),
                    ),
                  ),
                  if (tag != null) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: ShapeDecoration(
                        shape: StadiumBorder(
                          side: BorderSide(
                            color: selected ? Colors.black26 : Colors.white24,
                          ),
                        ),
                      ),
                      child: Text(
                        tag,
                        style: AppText.caption.copyWith(
                          color: ink,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                          letterSpacing: .6,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Episode rows from the TV's `episodes` labels, marking `episodeIndex`.
RemotePickerData remoteEpisodeRows(Map<String, dynamic> state) {
  final episodes = state['episodes'] as List? ?? const [];
  final current = state['episodeIndex'];
  return RemotePickerData(
    [for (final e in episodes) RemotePickerItem('$e')],
    current is num && current >= 0 && current < episodes.length
        ? current.toInt()
        : -1,
  );
}

/// Source rows from the TV's `sources`, tagged SUB/DUB/RAW from the optional
/// `kind` and marking the optional `selected`. Rows that would still read the
/// same get a running number, so every server can be told apart.
RemotePickerData remoteSourceRows(Map<String, dynamic> state) {
  final sources = [
    for (final s in state['sources'] as List? ?? const [])
      if (s is Map) s,
  ];
  final labels = [for (final s in sources) '${s['label'] ?? ''}'.trim()];
  final tags = [
    for (final s in sources)
      switch (s['kind']) {
        'sub' => 'SUB',
        'dub' => 'DUB',
        'raw' => 'RAW',
        _ => null,
      },
  ];
  final total = <String, int>{};
  for (var i = 0; i < sources.length; i++) {
    final key = '${labels[i]}\u0000${tags[i]}';
    total[key] = (total[key] ?? 0) + 1;
  }
  final seen = <String, int>{};
  final items = <RemotePickerItem>[];
  for (var i = 0; i < sources.length; i++) {
    final key = '${labels[i]}\u0000${tags[i]}';
    final n = seen[key] = (seen[key] ?? 0) + 1;
    final label = labels[i].isEmpty ? 'Source ${i + 1}' : labels[i];
    items.add(
      RemotePickerItem(total[key]! > 1 ? '$label  $n' : label, tag: tags[i]),
    );
  }
  return RemotePickerData(
    items,
    sources.indexWhere((s) => s['selected'] == true),
  );
}

/// The TV's tracks of one ExoPlayer-style [type] (1 audio, 2 video, 3 text),
/// in the order the TV sent them.
List<Map<dynamic, dynamic>> remoteTracksOf(
  Map<String, dynamic> state,
  int type,
) => [
  for (final t in state['tracks'] as List? ?? const [])
    if (t is Map && t['type'] == type) t,
];

/// Track rows for [type] behind a first "Off" (subtitles) or "Automatic"
/// row. The track the TV reports `selected` is marked; with none, the first
/// row is. Quality marks a track only when exactly one is selected (adaptive
/// streams select several) and otherwise "Automatic".
RemotePickerData remoteTrackRows(Map<String, dynamic> state, int type) {
  final tracks = remoteTracksOf(state, type);
  final picked = [
    for (var i = 0; i < tracks.length; i++)
      if (tracks[i]['selected'] == true) i,
  ];
  final selected = picked.isNotEmpty && (type != 2 || picked.length == 1)
      ? picked.first + 1
      : 0;
  return RemotePickerData([
    RemotePickerItem(type == 3 ? 'Off' : 'Automatic'),
    for (final t in tracks) RemotePickerItem('${t['label']}'),
  ], selected);
}
