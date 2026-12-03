import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/app_text.dart';
import 'remote_picker_sheet.dart';

/// One card of the TV Sources page as the phone sees it.
typedef RemoteSourceEntry = ({
  String id,
  String name,
  String subtitle,
  String kind,
});

/// The TV Search page's Sources cards from the remote's state
/// (`searchSource.entries`), or null when the TV does not send them (an
/// older TV, or no Search page on screen).
List<RemoteSourceEntry>? remoteSourceEntries(Map<String, dynamic> state) {
  final source = state['searchSource'];
  if (source is! Map || source['entries'] is! List) return null;
  return [
    for (final e in source['entries'] as List)
      if (e is Map && e['id'] is String && e['name'] is String)
        (
          id: e['id'] as String,
          name: e['name'] as String,
          subtitle: e['subtitle'] is String ? e['subtitle'] as String : '',
          kind: e['kind'] is String ? e['kind'] as String : '',
        ),
  ];
}

/// The ids the TV search runs on now (`searchSource.on`).
Set<String> remoteSourcesOn(Map<String, dynamic> state) {
  final source = state['searchSource'];
  final on = source is Map ? source['on'] : null;
  return on is List
      ? {
          for (final id in on)
            if (id is String) id,
        }
      : {};
}

/// Which cards the sheet shows.
enum _Filter { all, on, anime, movies }

/// Phone bottom sheet that works like the TV's Sources page: All / Turned
/// on / Anime / Movies & TV chips, a box to find a source, and any mix of
/// catalogues and sources turned on together. Nothing changes on the TV
/// until Done, which searches once on everything turned on.
class RemoteSourcesSheet extends StatefulWidget {
  /// Sheet over [entries] with [initialOn] turned on; [send] runs the TV
  /// search on the ids turned on and returns the TV's reply.
  const RemoteSourcesSheet({
    super.key,
    required this.entries,
    required this.initialOn,
    required this.send,
  });

  /// Every card, in the TV page's order.
  final List<RemoteSourceEntry> entries;

  /// Ids on when the sheet opened.
  final Set<String> initialOn;

  /// Sends the ids turned on to the TV.
  final Future<Map<String, dynamic>> Function(Set<String> ids) send;

  /// Opens the sheet.
  static Future<void> show(
    BuildContext context, {
    required List<RemoteSourceEntry> entries,
    required Set<String> initialOn,
    required Future<Map<String, dynamic>> Function(Set<String> ids) send,
  }) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: RemotePickerSheet.background,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) =>
        RemoteSourcesSheet(entries: entries, initialOn: initialOn, send: send),
  );

  @override
  State<RemoteSourcesSheet> createState() => _RemoteSourcesSheetState();
}

/// Holds the toggles, the chip filter and the find text.
class _RemoteSourcesSheetState extends State<RemoteSourcesSheet> {
  late final Set<String> _on = {...widget.initialOn};
  _Filter _filter = _Filter.all;
  String _find = '';

  /// Ids on when the current filter was picked: turned-on cards lead the
  /// list, and a card toggled since stays where it is until the filter or
  /// find text changes.
  late Set<String> _orderOn = {..._on};

  /// True while Done is waiting for the TV.
  bool _sending = false;

  /// Message from a refused Done.
  String? _error;

  /// The cards to show for the filter and find text, turned-on ones first.
  List<RemoteSourceEntry> get _shown {
    final find = _find.trim().toLowerCase();
    final shown = [
      for (final e in widget.entries)
        if (switch (_filter) {
              _Filter.all => true,
              _Filter.on => _orderOn.contains(e.id),
              _Filter.anime => e.kind == 'anime',
              _Filter.movies => e.kind == 'movies',
            } &&
            (find.isEmpty || e.name.toLowerCase().contains(find)))
          e,
    ];
    return [
      for (final e in shown)
        if (_orderOn.contains(e.id)) e,
      for (final e in shown)
        if (!_orderOn.contains(e.id)) e,
    ];
  }

  /// Turns [id] on or off.
  void _toggle(String id) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_on.remove(id)) _on.add(id);
    });
  }

  /// Shows [filter]'s cards.
  void _setFilter(_Filter filter) => setState(() {
    _filter = filter;
    _orderOn = {..._on};
  });

  /// Sends the toggles to the TV (only when they changed) and closes.
  Future<void> _done() async {
    final same =
        _on.length == widget.initialOn.length &&
        _on.containsAll(widget.initialOn);
    if (same) {
      Navigator.maybePop(context);
      return;
    }
    if (_on.isEmpty) {
      setState(() => _error = 'Turn on at least one source.');
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
    });
    final reply = await widget.send({..._on});
    if (!mounted) return;
    // The remote answers {} when the TV refused or did not answer.
    if (reply.isEmpty) {
      setState(() {
        _sending = false;
        _error = "Couldn't change that on the TV. Try again.";
      });
      return;
    }
    Navigator.maybePop(context);
  }

  @override
  Widget build(BuildContext context) {
    final shown = _shown;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .85,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Sources · ${_on.length} on',
                        style: AppText.headline.copyWith(color: Colors.white),
                      ),
                    ),
                    if (_on.isNotEmpty)
                      TextButton(
                        key: const ValueKey('remote-sources-all-off'),
                        onPressed: () => setState(_on.clear),
                        style: TextButton.styleFrom(
                          foregroundColor: Colors.white70,
                        ),
                        child: const Text('Turn all off'),
                      ),
                    FilledButton(
                      key: const ValueKey('remote-sources-done'),
                      onPressed: _sending ? null : _done,
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.white,
                        foregroundColor: const Color(0xFF0B0B0F),
                      ),
                      child: const Text('Done'),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: TextField(
                  key: const ValueKey('remote-sources-find'),
                  onChanged: (text) => setState(() {
                    _find = text;
                    _orderOn = {..._on};
                  }),
                  style: AppText.body.copyWith(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Find a source',
                    hintStyle: AppText.body.copyWith(color: Colors.white38),
                    prefixIcon: const Icon(
                      Icons.search_rounded,
                      color: Colors.white54,
                    ),
                    filled: true,
                    fillColor: const Color(0x17FFFFFF),
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(24),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              SizedBox(
                height: 44,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 20),
                  children: [
                    for (final (filter, label) in const [
                      (_Filter.all, 'All'),
                      (_Filter.on, 'Turned on'),
                      (_Filter.anime, 'Anime'),
                      (_Filter.movies, 'Movies & TV'),
                    ])
                      Padding(
                        padding: const EdgeInsets.only(right: 8, bottom: 6),
                        child: _GlassChip(
                          key: ValueKey('remote-sources-filter-${filter.name}'),
                          label: label,
                          on: _filter == filter,
                          onTap: () => _setFilter(filter),
                        ),
                      ),
                  ],
                ),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                  child: Text(
                    _error!,
                    style: AppText.caption.copyWith(color: Colors.white70),
                  ),
                ),
              if (shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
                  child: Text(
                    'No sources here.',
                    textAlign: TextAlign.center,
                    style: AppText.body.copyWith(color: Colors.white54),
                  ),
                )
              else
                Flexible(
                  child: ListView.builder(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                    itemCount: shown.length,
                    itemBuilder: (context, i) {
                      final e = shown[i];
                      return _SourceRow(
                        key: ValueKey('remote-source-${e.id}'),
                        entry: e,
                        on: _on.contains(e.id),
                        onTap: () => _toggle(e.id),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One source: a glass row with its name, language/kind line and a tick;
/// filled white when on.
class _SourceRow extends StatelessWidget {
  const _SourceRow({
    super.key,
    required this.entry,
    required this.on,
    required this.onTap,
  });

  final RemoteSourceEntry entry;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = on ? const Color(0xFF0B0B0F) : Colors.white;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        selected: on,
        button: true,
        child: Material(
          color: on ? Colors.white : const Color(0x17FFFFFF),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(
              color: on ? Colors.white : const Color(0x12FFFFFF),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          entry.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: AppText.body.copyWith(
                            color: ink,
                            fontWeight: on ? FontWeight.w600 : FontWeight.w500,
                          ),
                        ),
                        if (entry.subtitle.isNotEmpty)
                          Text(
                            entry.subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: AppText.caption.copyWith(
                              color: on ? Colors.black54 : Colors.white54,
                            ),
                          ),
                      ],
                    ),
                  ),
                  Icon(
                    on
                        ? Icons.check_circle_rounded
                        : Icons.add_circle_outline_rounded,
                    color: on ? ink : Colors.white38,
                    size: 22,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A rounded glass filter chip; the picked one is filled white.
class _GlassChip extends StatelessWidget {
  const _GlassChip({
    super.key,
    required this.label,
    required this.on,
    required this.onTap,
  });

  final String label;
  final bool on;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: on ? Colors.white : const Color(0x17FFFFFF),
      shape: StadiumBorder(
        side: BorderSide(color: on ? Colors.white : const Color(0x12FFFFFF)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          child: Text(
            label,
            style: AppText.body.copyWith(
              color: on ? const Color(0xFF0B0B0F) : Colors.white,
              fontSize: 14,
              fontWeight: on ? FontWeight.w600 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}
