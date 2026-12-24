import 'package:flutter/material.dart';

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/global_messenger.dart';

/// The Installed / Repositories / Updates tab bar every provider screen shares,
/// so the pill highlight and spacing are defined once.
/// [updates] puts a count beside the last label (Updates).
TabBar sourcesTabBar(
  List<String> labels, {
  TabController? controller,
  int updates = 0,
}) => TabBar(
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
  tabs: [
    for (final l in labels)
      if (updates > 0 && l == labels.last)
        Tab(
          height: 44,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  l,
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.fade,
                ),
              ),
              const SizedBox(width: 6),
              SourceCountBadge(updates),
            ],
          ),
        )
      else
        Tab(height: 44, text: l),
  ],
);

/// Shows [child] on some tabs only, moving with the tabs: it follows the finger
/// on a swipe and the slide on a tap. Buttons grow; with [slide] it also opens
/// and closes its height, so what is below doesn't jump.
class SourcesTabReveal extends StatelessWidget {
  const SourcesTabReveal({
    super.key,
    required this.controller,
    required this.tabs,
    required this.child,
    this.slide = false,
  });

  final TabController controller;
  final Set<int> tabs;
  final Widget child;
  final bool slide;

  double get _amount {
    final value = controller.animation!.value;
    // A tap can pass over a tab in between, which must not flash its button.
    final (from, to) = controller.indexIsChanging
        ? (controller.previousIndex, controller.index)
        : (value.floor(), value.ceil());
    final start = tabs.contains(from) ? 1.0 : 0.0;
    final end = tabs.contains(to) ? 1.0 : 0.0;
    if (start == end) return end;
    return start +
        (end - start) * ((value - from) / (to - from)).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: controller.animation!,
    child: child,
    builder: (context, child) {
      final amount = _amount;
      if (amount == 0) return const SizedBox.shrink();
      return IgnorePointer(
        ignoring: amount < 1,
        child: slide
            ? ClipRect(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  heightFactor: amount,
                  child: Opacity(opacity: amount, child: child),
                ),
              )
            : Transform.scale(scale: amount, child: child),
      );
    },
  );
}

/// The title of a tabbed provider screen, with a header button that comes and
/// goes with the tabs.
Widget sourcesTabTitle(String title, {required Widget action}) => Row(
  children: [
    Expanded(
      child: Text(
        title,
        style: AppText.barTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    ),
    action,
  ],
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
    this.icon,
  });

  /// Unique within the list (a repo can repeat a name).
  final String id;
  final String name;

  /// "v1 → v2", whatever the provider can say about the change.
  final String detail;

  /// Where it comes from (repo name), shown under the name.
  final String? group;

  /// Logo url, for the flat style.
  final String? icon;

  /// Installs the newer version. Throws on failure.
  final Future<void> Function() apply;
}

/// Small filled count, for "this many updates".
class SourceCountBadge extends StatelessWidget {
  const SourceCountBadge(this.count, {super.key});
  final int count;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 20),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: AppColors.accent,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      '$count',
      textAlign: TextAlign.center,
      style: AppText.caption.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w800,
        color: onAccent,
      ),
    ),
  );
}

Color get onAccent =>
    ThemeData.estimateBrightnessForColor(AppColors.accent) == Brightness.dark
    ? Colors.white
    : Colors.black;

/// One line of a provider screen: a round logo, a name, a quiet detail line and
/// whatever the row can do. Sits straight on the page, with no card behind it.
/// Repos and sources both use it.
class SourceRow extends StatelessWidget {
  const SourceRow({
    super.key,
    required this.name,
    required this.detail,
    this.icon,
    this.logoSize = 42,
    this.labels = const [],
    this.warning,
    this.active = false,
    this.dimmed = false,
    this.onTap,
    this.onLongPress,
    this.leading,
    this.trailing = const [],
  });

  final String name;
  final String detail;
  final String? icon;
  final double logoSize;

  /// Short tags in front of [detail] ("Beta", "18+").
  final List<String> labels;

  /// A tag drawn in red before the others ("Down").
  final String? warning;
  final bool active;
  final bool dimmed;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  /// Replaces the plain round logo.
  final Widget? leading;
  final List<Widget> trailing;

  Widget _tag(String text, {bool warn = false}) => Container(
    margin: const EdgeInsetsDirectional.only(end: 6),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
    decoration: BoxDecoration(
      color: warn ? const Color(0xFF4A211D) : AppColors.surface2,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Text(
      text,
      style: AppText.caption.copyWith(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        color: warn ? const Color(0xFFFFB0A8) : AppColors.textPrimary,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    onLongPress: onLongPress,
    child: Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(18, 10, 10, 10),
      child: Row(
        children: [
          Opacity(
            opacity: dimmed ? 0.45 : 1,
            child:
                leading ??
                SourceIconTile(
                  name: name,
                  icon: icon,
                  size: logoSize,
                  round: true,
                ),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  style: AppText.headline.copyWith(
                    fontSize: 15.5,
                    color: active
                        ? AppColors.accent
                        : dimmed
                        ? AppColors.textSecondary
                        : AppColors.textPrimary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 3),
                // One text, so the tags give way too when space is short.
                Text.rich(
                  TextSpan(
                    children: [
                      if (warning != null)
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: _tag(warning!, warn: true),
                        ),
                      for (final l in labels)
                        WidgetSpan(
                          alignment: PlaceholderAlignment.middle,
                          child: _tag(l),
                        ),
                      TextSpan(text: detail),
                    ],
                  ),
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          ...trailing,
        ],
      ),
    ),
  );
}

/// The tonal pill the provider rows use for Install and Update; a spinner of
/// the same size while [busy].
class SourcePillButton extends StatelessWidget {
  const SourcePillButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.busy = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final bool busy;

  @override
  Widget build(BuildContext context) => busy
      ? SizedBox(
          width: 76,
          height: 36,
          child: Center(
            child: SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: AppColors.accent,
              ),
            ),
          ),
        )
      : FilledButton(
          onPressed: onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: AppColors.accent.withValues(alpha: 0.16),
            foregroundColor: AppColors.accent,
            elevation: 0,
            minimumSize: const Size(76, 36),
            padding: const EdgeInsets.symmetric(horizontal: 16),
            shape: const StadiumBorder(),
          ),
          child: Text(label),
        );
}

/// One line of [showSourceMenu].
class SourceMenuItem {
  const SourceMenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;
}

/// The bottom sheet behind a row's ⋮ button. [about] is a longer text under the
/// name.
Future<void> showSourceMenu(
  BuildContext context, {
  required String name,
  String detail = '',
  String about = '',
  String? icon,
  required List<SourceMenuItem> items,
}) => showModalBottomSheet<void>(
  context: context,
  backgroundColor: AppColors.surface,
  showDragHandle: true,
  isScrollControlled: true,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
  ),
  builder: (sheet) => SafeArea(
    child: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SourceRow(name: name, detail: detail, icon: icon, logoSize: 46),
          if (about.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 8),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  about,
                  style: AppText.caption.copyWith(
                    color: AppColors.textSecondary,
                  ),
                ),
              ),
            ),
          const SizedBox(height: 4),
          for (final item in items)
            ListTile(
              contentPadding: const EdgeInsetsDirectional.only(
                start: 29,
                end: 20,
              ),
              horizontalTitleGap: 26,
              leading: Icon(
                item.icon,
                size: 22,
                color: item.destructive
                    ? Theme.of(sheet).colorScheme.error
                    : AppColors.textSecondary,
              ),
              title: Text(
                item.label,
                style: AppText.headline.copyWith(
                  fontSize: 15.5,
                  color: item.destructive
                      ? Theme.of(sheet).colorScheme.error
                      : null,
                ),
              ),
              onTap: () {
                Navigator.of(sheet).pop();
                item.onTap();
              },
            ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  ),
);

/// Which languages a provider's repo lists show. [counts] is language code →
/// number of sources, so only languages the repos have are listed, most sources
/// first.
Future<void> showSourceLanguages(
  BuildContext context, {
  required Listenable listenable,
  required Map<String, int> counts,
  required String Function(String code) label,
  required bool Function(String code) isOn,
  required void Function(String code, bool on) onChanged,
  required VoidCallback onShowAll,
}) {
  final codes = counts.keys.toList()
    ..sort((a, b) {
      final byCount = counts[b]!.compareTo(counts[a]!);
      return byCount != 0 ? byCount : label(a).compareTo(label(b));
    });
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: AppColors.surface,
    showDragHandle: true,
    // Tall: at the default half height most languages were out of sight.
    isScrollControlled: true,
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.85,
    ),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (_) => SafeArea(
      child: ListenableBuilder(
        listenable: listenable,
        builder: (context, _) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(20, 0, 8, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.languages,
                      style: AppText.headline,
                    ),
                  ),
                  TextButton(
                    onPressed: codes.every(isOn) ? null : onShowAll,
                    child: Text(context.l10n.showAllProviders),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                itemCount: codes.length,
                itemBuilder: (context, i) => CheckboxListTile(
                  value: isOn(codes[i]),
                  activeColor: AppColors.accent,
                  visualDensity: const VisualDensity(vertical: -3),
                  title: Text.rich(
                    TextSpan(
                      text: label(codes[i]),
                      children: [
                        TextSpan(
                          text: '  ${counts[codes[i]]}',
                          style: AppText.caption,
                        ),
                      ],
                    ),
                  ),
                  onChanged: (on) => onChanged(codes[i], on ?? false),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// The Updates tab: what has a newer version, with an Update button on each
/// row. It only reuses each provider's own update call.
///
/// [flat] is the newer look: rows straight on the page, with a count and an
/// Update all button on top.
class SourceUpdatesTab extends StatefulWidget {
  const SourceUpdatesTab({super.key, required this.items, this.flat = false});
  final List<SourceUpdateItem> items;
  final bool flat;

  @override
  State<SourceUpdatesTab> createState() => _SourceUpdatesTabState();
}

class _SourceUpdatesTabState extends State<SourceUpdatesTab>
    with AutomaticKeepAliveClientMixin {
  final _busy = <String>{};
  bool _all = false;

  /// Swiping to another tab mid-update must not lose the progress.
  @override
  bool get wantKeepAlive => _all || _busy.isNotEmpty;

  void _changed() {
    if (!mounted) return;
    setState(() {});
    updateKeepAlive();
  }

  Future<void> _run(
    SourceUpdateItem item,
    ScaffoldMessengerState messenger,
  ) async {
    if (!_busy.add(item.id)) return;
    final l10n = globalL10n;
    _changed();
    try {
      await item.apply();
      messenger
        ..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(l10n.updatedName(item.name))));
    } catch (e) {
      messenger
        ..clearSnackBars()
        ..showSnackBar(
          SnackBar(content: Text(l10n.srcUpdateFailedName(item.name, '$e'))),
        );
    } finally {
      _busy.remove(item.id);
      _changed();
    }
  }

  /// One after the other: each update reloads the source list. Carries on if
  /// the viewer leaves the screen.
  Future<void> _runAll() async {
    final messenger = ScaffoldMessenger.of(context);
    _all = true;
    _changed();
    for (final item in [...widget.items]) {
      // Already done from its own button meanwhile.
      if (mounted && !widget.items.any((i) => i.id == item.id)) continue;
      await _run(item, messenger);
    }
    _all = false;
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final items = widget.items;
    if (items.isEmpty) {
      return EmptyState(
        icon: Icons.check_circle_outline_rounded,
        message: context.l10n.srcUpToDate,
      );
    }
    if (!widget.flat) {
      return ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        itemCount: items.length,
        itemBuilder: (_, i) => _UpdateRow(
          key: ValueKey(items[i].id),
          item: items[i],
          busy: _busy.contains(items[i].id),
          onUpdate: () => _run(items[i], ScaffoldMessenger.of(context)),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 8, bottom: 96),
      itemCount: items.length + 1,
      itemBuilder: (context, i) {
        if (i == 0) {
          return Padding(
            padding: const EdgeInsetsDirectional.fromSTEB(18, 4, 10, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    items.length == 1
                        ? context.l10n.oneUpdate
                        : context.l10n.nUpdates(items.length),
                    style: AppText.headline,
                  ),
                ),
                if (items.length > 1)
                  SourcePillButton(
                    label: context.l10n.srcUpdateAll,
                    onPressed: _all ? null : _runAll,
                  ),
              ],
            ),
          );
        }
        final item = items[i - 1];
        return SourceRow(
          key: ValueKey(item.id),
          name: item.name,
          icon: item.icon,
          detail: item.group == null
              ? item.detail
              : '${item.detail} • ${item.group}',
          trailing: [
            SourcePillButton(
              label: context.l10n.update,
              busy: _busy.contains(item.id),
              onPressed: _all
                  ? null
                  : () => _run(item, ScaffoldMessenger.of(context)),
            ),
          ],
        );
      },
    );
  }
}

class _UpdateRow extends StatelessWidget {
  const _UpdateRow({
    super.key,
    required this.item,
    required this.busy,
    required this.onUpdate,
  });
  final SourceUpdateItem item;
  final bool busy;
  final VoidCallback onUpdate;

  @override
  Widget build(BuildContext context) {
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
          if (busy)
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
              onPressed: onUpdate,
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                elevation: 0,
                minimumSize: const Size(96, 36),
                shape: const StadiumBorder(),
              ),
              child: Text(context.l10n.update),
            ),
        ],
      ),
    );
  }
}
