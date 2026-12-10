import 'package:flutter/material.dart';

import '../../core/ui/floating_glass_header.dart';
import '../../core/models/watch_status.dart';
import '../../core/playback/category_store.dart';
import '../../core/profiles/profile_scope.dart';
import '../../l10n/l10n.dart';
import 'library_filter.dart';

/// Lets the user put My List's tabs (All, Watching, Completed...) in their own
/// order. Drag by the handle, or use the arrows (focusable, so a TV remote
/// works too).
class ArrangeTabsScreen extends StatefulWidget {
  const ArrangeTabsScreen({
    super.key,
    required this.reading,
    required this.categories,
    this.profileId = kDefaultProfileId,
  });
  final bool reading;
  final List<ListCategory> categories;
  final String profileId;

  @override
  State<ArrangeTabsScreen> createState() => _ArrangeTabsScreenState();
}

class _ArrangeTabsScreenState extends State<ArrangeTabsScreen> {
  late final Map<String, String> _categories = {
    for (final category in widget.categories)
      'cat:${category.id}': category.name,
  };
  late final List<String> _ids = orderLibraryTabs(
    [...defaultLibraryTabIds, ..._categories.keys],
    (id) => id,
    profileId: widget.profileId,
  );

  String _label(String id) => id == 'all'
      ? context.l10n.all
      : _categories[id] ??
            shortLabelFor(
              WatchStatus.values.firstWhere((s) => 'status:${s.name}' == id),
              reading: widget.reading,
            );

  void _move(int from, int to) {
    if (to < 0 || to >= _ids.length) return;
    setState(() => _ids.insert(to, _ids.removeAt(from)));
  }

  Future<void> _done() async {
    await LibraryTabPrefs.save(_ids, profileId: widget.profileId);
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: floatingGlassPageAppBar(
      AppBar(
        title: const Text('Arrange tabs'),
        actions: [
          IconButton(
            tooltip: 'Done',
            onPressed: _done,
            icon: const Icon(Icons.check_rounded),
          ),
        ],
      ),
    ),
    body: ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: _ids.length,
      onReorderItem: _move,
      itemBuilder: (context, i) => ListTile(
        key: ValueKey(_ids[i]),
        title: Text(_label(_ids[i])),
        leading: ReorderableDragStartListener(
          index: i,
          child: const Icon(Icons.drag_handle_rounded),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: 'Move up',
              icon: const Icon(Icons.keyboard_arrow_up_rounded),
              onPressed: i == 0 ? null : () => _move(i, i - 1),
            ),
            IconButton(
              tooltip: 'Move down',
              icon: const Icon(Icons.keyboard_arrow_down_rounded),
              onPressed: i == _ids.length - 1 ? null : () => _move(i, i + 1),
            ),
          ],
        ),
      ),
    ),
  );
}
