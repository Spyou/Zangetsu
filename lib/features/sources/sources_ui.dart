import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/states.dart';

/// The Installed / Repositories / Updates tab bar every provider screen shares,
/// so the pill highlight and spacing are defined once.
TabBar sourcesTabBar(List<String> labels, {TabController? controller}) =>
    TabBar(
      controller: controller,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      indicator: BoxDecoration(
        color: AppColors.accent.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(22),
      ),
      indicatorSize: TabBarIndicatorSize.tab,
      indicatorPadding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
      labelColor: AppColors.accent,
      unselectedLabelColor: AppColors.textSecondary,
      labelStyle: AppText.headline.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
      ),
      unselectedLabelStyle: AppText.headline.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w500,
      ),
      dividerHeight: 0,
      splashBorderRadius: BorderRadius.circular(22),
      overlayColor: const WidgetStatePropertyAll(Colors.transparent),
      tabs: [for (final l in labels) Tab(height: 44, text: l)],
    );

/// The Add-repo button, in the Material 3 tonal style.
FloatingActionButton sourcesFab({
  required VoidCallback? onPressed,
  required String label,
}) => FloatingActionButton.extended(
  onPressed: onPressed,
  elevation: 1,
  highlightElevation: 2,
  backgroundColor: Color.alphaBlend(
    AppColors.accent.withValues(alpha: 0.22),
    AppColors.surface,
  ),
  foregroundColor: AppColors.accent,
  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
  icon: const Icon(Icons.add),
  label: Text(label, style: AppText.button.copyWith(color: AppColors.accent)),
);

/// One extension that has a newer version available.
class SourceUpdateItem {
  const SourceUpdateItem({
    required this.id,
    required this.name,
    required this.detail,
    required this.apply,
    this.group,
  });

  /// Unique within the list (a repo can repeat a name).
  final String id;
  final String name;

  /// "v1 → v2", whatever the provider can say about the change.
  final String detail;

  /// Where it comes from (repo name), shown under the name.
  final String? group;

  /// Installs the newer version. Throws on failure.
  final Future<void> Function() apply;
}

/// The Updates tab: what has a newer version, with an Update button on each
/// row. It only reuses each provider's own update call.
class SourceUpdatesTab extends StatelessWidget {
  const SourceUpdatesTab({super.key, required this.items});
  final List<SourceUpdateItem> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) {
      return const EmptyState(
        icon: Icons.check_circle_outline_rounded,
        message: 'Everything is up to date',
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      itemCount: items.length,
      itemBuilder: (_, i) =>
          _UpdateRow(key: ValueKey(items[i].id), item: items[i]),
    );
  }
}

class _UpdateRow extends StatefulWidget {
  const _UpdateRow({super.key, required this.item});
  final SourceUpdateItem item;

  @override
  State<_UpdateRow> createState() => _UpdateRowState();
}

class _UpdateRowState extends State<_UpdateRow> {
  bool _busy = false;

  Future<void> _update() async {
    final messenger = ScaffoldMessenger.of(context);
    final name = widget.item.name;
    setState(() => _busy = true);
    try {
      await widget.item.apply();
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text('Updated $name')));
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text("Couldn't update $name: $e")));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.name,
                  style: AppText.headline.copyWith(fontSize: 15),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  item.group == null
                      ? item.detail
                      : '${item.detail} • ${item.group}',
                  style: AppText.caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (_busy)
            const SizedBox(
              width: 96,
              height: 36,
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else
            FilledButton(
              onPressed: _update,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                minimumSize: const Size(96, 36),
                shape: const StadiumBorder(),
              ),
              child: const Text('Update'),
            ),
        ],
      ),
    );
  }
}
