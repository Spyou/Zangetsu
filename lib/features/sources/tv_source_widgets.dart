import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_focusable.dart';
import '../../core/tv/tv_list_focusable.dart';
import '../../core/tv/tv_row_list_nav.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/tv/tv_two_panels.dart';
import '../../core/ui/source_icon_tile.dart';
import '../../core/ui/states.dart';
import '../../l10n/l10n.dart';
import 'locked_sources_banner.dart';
import 'sources_search_field.dart';

const _dim = Color(0xFFB2B2BE);

/// One entry of a provider page's menu; [body] shows on the right.
class TvSourcesTab {
  const TvSourcesTab({
    required this.icon,
    required this.label,
    required this.body,
    this.count,
    this.help,
  });

  final IconData icon;
  final String label;
  final int? count;
  final String? help;
  final Widget body;
}

/// Something the menu does right away, such as adding a repository.
class TvSourcesAction {
  const TvSourcesAction({
    this.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.help,
  });

  final Key? key;
  final IconData icon;
  final String label;
  final String? help;
  final VoidCallback? onTap;
}

/// A provider's page on TV: its lists, search and actions on the left, the
/// open list on the right.
class TvSourcesPage extends StatefulWidget {
  const TvSourcesPage({
    super.key,
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.tabs,
    this.actions = const [],
    this.search,
    this.onSearch,
    this.searchHint,
  });

  final IconData icon;
  final Color tint;
  final String title;
  final String subtitle;
  final List<TvSourcesTab> tabs;
  final List<TvSourcesAction> actions;
  final TextEditingController? search;
  final ValueChanged<String>? onSearch;
  final String? searchHint;

  @override
  State<TvSourcesPage> createState() => _TvSourcesPageState();
}

class _TvSourcesPageState extends State<TvSourcesPage> {
  final _panelsKey = GlobalKey<TvTwoPanelsState>();
  final _help = ValueNotifier<String?>(null);
  late final _nodes = [
    for (final tab in widget.tabs)
      FocusNode(debugLabel: 'tv-sources-${tab.label}'),
  ];
  int _tab = 0;
  bool _inPanel = false;

  @override
  void initState() {
    super.initState();
    // The right panel's navigator takes the focus a row's autofocus asks for.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _nodes.first.requestFocus();
    });
  }

  @override
  void dispose() {
    for (final node in _nodes) {
      node.dispose();
    }
    _help.dispose();
    super.dispose();
  }

  void _show(int tab) {
    if (_tab != tab) setState(() => _tab = tab);
    _help.value = widget.tabs[tab].help;
  }

  Widget _menuRow(
    TvSettingsRow row, {
    VoidCallback? onFocus,
    String? help,
    Key? key,
  }) => Padding(
    key: key,
    padding: const EdgeInsets.only(bottom: 1),
    child: Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (!focused) return;
        _panelsKey.currentState?.onLeftFocused();
        _help.value = help;
        onFocus?.call();
      },
      child: row,
    ),
  );

  Widget _header() => SizedBox(
    height: 76,
    child: Row(
      children: [
        const SizedBox(width: 2),
        // For a touch screen or mouse; the remote has its own Back key.
        Semantics(
          button: true,
          label: MaterialLocalizations.of(context).backButtonTooltip,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => Navigator.of(context).pop(),
            child: const Icon(
              Icons.chevron_left_rounded,
              size: 26,
              color: Colors.white,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: widget.tint.withValues(alpha: 0.18),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(widget.icon, color: widget.tint, size: 21),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: AppText.headline.copyWith(
                  fontSize: 17,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                widget.subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.caption.copyWith(fontSize: 13.5, color: _dim),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _menu() {
    final search = widget.search;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          for (final (i, tab) in widget.tabs.indexed)
            _menuRow(
              TvSettingsRow(
                title: tab.label,
                icon: tab.icon,
                height: 44,
                fontSize: 16.5,
                focusNode: _nodes[i],
                selected: i == _tab,
                trailing: tab.count == null
                    ? null
                    : TvSettingsValue('${tab.count}', chevron: false),
                onTap: () {
                  // A touch opens a list without having focused it first.
                  _show(i);
                  _panelsKey.currentState?.enter();
                },
              ),
              help: tab.help,
              onFocus: () => _show(i),
            ),
          if (search != null || widget.actions.isNotEmpty)
            Container(
              height: 1,
              margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: Colors.white.withValues(alpha: 0.08),
            ),
          if (search != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (focused) {
                  if (!focused) return;
                  _panelsKey.currentState?.onLeftFocused();
                  _help.value = 'OK to type. Searches the open list';
                },
                child: SourcesSearchField(
                  controller: search,
                  onChanged: widget.onSearch!,
                  hint: widget.searchHint,
                  onTvSubmitted: () => _panelsKey.currentState?.enter(),
                ),
              ),
            ),
          for (final action in widget.actions)
            _menuRow(
              key: action.key,
              TvSettingsRow(
                title: action.label,
                icon: action.icon,
                height: 44,
                fontSize: 16.5,
                onTap: action.onTap,
              ),
              help: action.help,
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tab = widget.tabs[_tab];
    final panels = TvTwoPanels(
      key: _panelsKey,
      leftFocus: () => _nodes[_tab],
      help: _help,
      open: (page) async => _panelsKey.currentState?.push(page),
      host: () => Navigator.of(context),
      onInPanelChanged: () =>
          setState(() => _inPanel = _panelsKey.currentState!.inPanel),
      left: _menu(),
      page: TvSettingsPanelPage(
        // A new list per tab, so each one opens at its top.
        key: ValueKey(_tab),
        root: true,
        title: tab.label,
        body: tab.body,
      ),
    );
    return PopScope(
      canPop: !_inPanel,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _panelsKey.currentState?.back();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: TvSourcesInset(child: panels),
      ),
    );
  }
}

/// Keeps a page off the screen edges when it was not opened inside the TV
/// menu, which already insets its pages.
class TvSourcesInset extends StatelessWidget {
  const TvSourcesInset({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => Padding(
      padding: box.maxWidth >= MediaQuery.sizeOf(context).width
          ? const EdgeInsets.fromLTRB(40, 24, 40, 24)
          : const EdgeInsets.only(bottom: 8),
      child: child,
    ),
  );
}

/// The list on the right: one lazy list, so only rows on screen are built.
class TvSourcesList extends StatelessWidget {
  const TvSourcesList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.emptyIcon,
    required this.emptyMessage,
    this.top = const [],
    this.loading = false,
    this.indexOf,
  });

  final int itemCount;
  final Widget Function(BuildContext context, int index) itemBuilder;
  final IconData emptyIcon;
  final String emptyMessage;

  /// Notes above the rows.
  final List<Widget> top;

  /// Shows a spinner instead of the empty message.
  final bool loading;

  /// Where a row's key is now, so rows keep their state when others move.
  final int? Function(Key key)? indexOf;

  @override
  Widget build(BuildContext context) => TvRowListNav(
    child: ListView.builder(
      padding: const EdgeInsets.only(bottom: 14),
      // Rows a little past the edge are ready before the D-pad gets there.
      scrollCacheExtent: const ScrollCacheExtent.pixels(400),
      itemCount: itemCount + 1,
      findChildIndexCallback: indexOf == null
          ? null
          : (key) {
              final i = indexOf!(key);
              return i == null ? null : i + 1;
            },
      itemBuilder: (context, i) {
        if (i > 0) return itemBuilder(context, i - 1);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const LockedSourcesBanner(),
            ...top,
            if (itemCount == 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(40, 90, 40, 0),
                child: loading
                    ? const TvSourceSpinner()
                    : EmptyState(icon: emptyIcon, message: emptyMessage),
              ),
          ],
        );
      },
    ),
  );
}

/// One source: OK works the row, and Right reaches its [actions].
class TvSourceRow extends StatelessWidget {
  const TvSourceRow({
    super.key,
    required this.name,
    required this.onTap,
    this.detail,
    this.iconUrl,
    this.leading,
    this.help,
    this.semanticLabel,
    this.value,
    this.valueAccent = false,
    this.isOn,
    this.dim = false,
    this.nsfw = false,
    this.busy = false,
    this.actions = const [],
  });

  final String name;
  final String? detail;
  final String? iconUrl;

  /// In place of the usual source icon.
  final Widget? leading;
  final String? help;
  final String? semanticLabel;

  /// What OK does or the state it is in: "Install", "In use".
  final String? value;
  final bool valueAccent;

  /// Draws a switch at the end, for rows where OK turns the source on or off.
  final bool? isOn;
  final bool dim;
  final bool nsfw;
  final bool busy;
  final VoidCallback onTap;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: TvSettingsRow(
          title: name,
          detail: detail ?? '',
          leading:
              leading ?? SourceIconTile(size: 36, name: name, icon: iconUrl),
          help: help,
          semanticLabel: semanticLabel,
          dim: dim,
          height: 56,
          onTap: busy ? () {} : onTap,
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (nsfw) const _NsfwTag(),
              if (busy)
                const TvSourceSpinner()
              else if (isOn != null)
                TvSettingsSwitch(value: isOn!)
              else if (value != null)
                Flexible(child: _RowValue(value!, accent: valueAccent)),
            ],
          ),
        ),
      ),
      if (!busy) ...actions,
    ],
  );
}

class _RowValue extends StatelessWidget {
  const _RowValue(this.text, {required this.accent});

  final String text;
  final bool accent;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: AppText.body.copyWith(
      fontSize: 15,
      fontWeight: accent ? FontWeight.w600 : FontWeight.w400,
      color: TvSettingsRowFocus.of(context)
          ? const Color(0xFF3D3D49)
          : accent
          ? AppColors.accent
          : _dim,
    ),
  );
}

class _NsfwTag extends StatelessWidget {
  const _NsfwTag();

  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsetsDirectional.only(end: 12),
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: AppColors.accent.withValues(alpha: 0.15),
      borderRadius: BorderRadius.circular(5),
    ),
    child: Text(
      context.l10n.nsfw,
      style: AppText.caption.copyWith(
        fontSize: 12,
        fontWeight: FontWeight.w600,
        color: AppColors.accent,
      ),
    ),
  );
}

/// A small button at the end of a source or repository row.
class TvSourceButton extends StatelessWidget {
  const TvSourceButton({
    super.key,
    this.icon,
    this.label,
    this.isOn,
    required this.semanticLabel,
    required this.onTap,
    this.help,
    this.accent = false,
  }) : assert(icon != null || label != null || isOn != null);

  final IconData? icon;
  final String? label;

  /// Draws a switch.
  final bool? isOn;
  final String semanticLabel;
  final String? help;
  final bool accent;

  /// Null draws it greyed out; it keeps its place, so focus isn't lost.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (focused) {
      if (focused) TvSettingsPanel.maybeOf(context)?.help.value = help;
    },
    child: TvListFocusable(
      variant: TvFocusVariant.none,
      // Some of these open a dialog. Acts on release, so the dialog doesn't get
      // it, and ignores the release of the OK that closed the dialog.
      requireKeyDown: true,
      semanticLabel: semanticLabel,
      onTap: onTap ?? () {},
      builder: (focused) {
        if (focused) TvSettingsPanel.refreshHelp(context, help);
        final color = focused
            ? const Color(0xFF111117)
            : accent
            ? AppColors.accent
            : const Color(0xFFD6D6DF);
        return ExcludeSemantics(
          child: TvSettingsRowFocus(
            focused: focused,
            child: Container(
              height: 46,
              constraints: const BoxConstraints(minWidth: 44),
              margin: const EdgeInsetsDirectional.only(start: 4),
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: focused ? const Color(0xFFF4F4F8) : null,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Opacity(
                opacity: onTap == null ? 0.4 : 1,
                child: isOn != null
                    ? TvSettingsSwitch(value: isOn!)
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (icon != null) Icon(icon, size: 21, color: color),
                          if (icon != null && label != null)
                            const SizedBox(width: 6),
                          if (label != null)
                            Text(
                              label!,
                              maxLines: 1,
                              style: AppText.body.copyWith(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w500,
                                color: color,
                              ),
                            ),
                        ],
                      ),
              ),
            ),
          ),
        );
      },
    ),
  );
}

/// The name of a group of sources; OK folds or opens it.
class TvSourceGroup extends StatelessWidget {
  const TvSourceGroup({
    super.key,
    required this.title,
    required this.open,
    required this.onToggle,
    required this.semanticLabel,
    this.detail,
    this.count,
    this.first = false,
    this.actions = const [],
  });

  final String title;
  final String? detail;
  final int? count;
  final bool open;
  final bool first;
  final VoidCallback onToggle;
  final String semanticLabel;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: first ? 0 : 8),
    child: Row(
      children: [
        Expanded(
          child: TvSettingsRow(
            title: title,
            detail: detail,
            icon: open
                ? Icons.expand_more_rounded
                : Icons.chevron_right_rounded,
            help: open ? 'OK to fold this group' : 'OK to open this group',
            semanticLabel: semanticLabel,
            trailing: count == null
                ? null
                : TvSettingsValue('$count', chevron: false),
            onTap: onToggle,
          ),
        ),
        ...actions,
      ],
    ),
  );
}

/// A line under a group that has no rows to show.
class TvSourceNote extends StatelessWidget {
  const TvSourceNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(49, 6, 14, 12),
    child: Text(
      text,
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
      style: AppText.body.copyWith(fontSize: 14.5, color: _dim),
    ),
  );
}

class TvSourceSpinner extends StatelessWidget {
  const TvSourceSpinner({super.key});

  @override
  Widget build(BuildContext context) => Center(
    widthFactor: 1,
    heightFactor: 1,
    child: SizedBox.square(
      dimension: 20,
      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.accent),
    ),
  );
}
