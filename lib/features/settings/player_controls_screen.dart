import '../../core/ui/settings_search_target.dart';
import 'settings_scaffold.dart';
import 'package:flutter/material.dart';

import '../../core/di/injector.dart';
import '../../core/playback/playback_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import '../player/player_controls_config.dart';

/// Arrange the player's controls: which bar each one sits on, in what order,
/// and which are put away.
///
/// Hidden controls stay reachable in the player's ⋮ More sheet, so nothing
/// here can make a feature unavailable — it only decides what's one tap away.
class PlayerControlsScreen extends StatefulWidget {
  const PlayerControlsScreen({super.key});

  @override
  State<PlayerControlsScreen> createState() => _PlayerControlsScreenState();
}

class _PlayerControlsScreenState extends State<PlayerControlsScreen> {
  final PlaybackPrefs _prefs = sl<PlaybackPrefs>();
  late List<String> _top;
  late List<String> _left;
  late List<String> _right;

  @override
  void initState() {
    super.initState();
    final cfg = PlayerControlsConfig(
      top: _prefs.playerBarTop ?? PlayerControlsConfig.defaultTop,
      left: _prefs.playerBarLeft ?? PlayerControlsConfig.defaultLeft,
      right: _prefs.playerBarRight ?? PlayerControlsConfig.defaultRight,
    ).sanitised();
    _top = [...cfg.top];
    _left = [...cfg.left];
    _right = [...cfg.right];
  }

  PlayerControlsConfig get _cfg =>
      PlayerControlsConfig(top: _top, left: _left, right: _right);

  void _apply(VoidCallback change) {
    setState(change);
    _prefs.setPlayerBar(_top, _left, _right);
  }

  // onReorderItem (not the deprecated onReorder) already accounts for the
  // dragged row being lifted out, so `to` needs no off-by-one correction.
  void _reorder(List<String> list, int from, int to) =>
      _apply(() => list.insert(to, list.removeAt(from)));

  void _moveTo(String id, ControlSlot slot) => _apply(() {
    // Enforced here as well as in the menu — the menu greys the option out,
    // but the cap shouldn't depend on the UI being the only way in.
    if (slot == ControlSlot.top &&
        !_top.contains(id) &&
        _top.length >= PlayerControlsConfig.maxTop) {
      return;
    }
    _top.remove(id);
    _left.remove(id);
    _right.remove(id);
    switch (slot) {
      case ControlSlot.top:
        _top.add(id);
      case ControlSlot.left:
        _left.add(id);
      case ControlSlot.right:
        _right.add(id);
      case ControlSlot.hidden:
        break; // hidden is "in no list"
    }
  });

  Future<void> _reset() async {
    await _prefs.resetPlayerBar();
    if (!mounted) return;
    setState(() {
      _top = [...PlayerControlsConfig.defaultTop];
      _left = [...PlayerControlsConfig.defaultLeft];
      _right = [...PlayerControlsConfig.defaultRight];
    });
  }

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: context.l10n.playerControls,
      actions: [
        Builder(
          builder: (ctx) => TextButton(
            onPressed: _reset,
            child: Text(
              context.l10n.reset,
              style: AppText.body.copyWith(
                color: SettingsPresentation.accent(
                  ctx,
                  Theme.of(ctx).scaffoldBackgroundColor,
                ),
              ),
            ),
          ),
        ),
      ],
      body: SettingsSearchList(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
        children: [
          _preview(),
          const SizedBox(height: 4),
          for (final slot in ControlSlot.values) ...[
            SettingsSectionLabel(
              slot == ControlSlot.top
                  // Shown so the limit is visible before you hit it, rather
                  // than discovered as a greyed-out menu item.
                  ? '${slot.label} · ${_top.length}/${PlayerControlsConfig.maxTop}'
                  : slot.label,
            ),
            _card(slot),
          ],
          Builder(
            builder: (ctx) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Text(
                context.l10n.playerControlsHelp,
                style: AppText.caption.copyWith(
                  color: SettingsPresentation.subtitleColor(ctx),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// A miniature of both bars. Without it you're editing lists and guessing
  /// what the player ends up looking like — and it's the only way to see the
  /// title being squeezed as controls pile into the top bar.
  Widget _preview() {
    Widget icons(List<String> ids) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final id in ids)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Icon(
              controlById(id)?.icon ?? Icons.help_outline,
              size: 16,
              color: Colors.white,
            ),
          ),
      ],
    );

    Widget group(List<String> ids) => DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(19),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
        child: icons(ids),
      ),
    );

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: SizedBox(
          height: 116,
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Color(0xFF2B3350),
                  Color(0xFF4A3450),
                  Color(0xFF233042),
                ],
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                children: [
                  // Top bar: back, the title, then whatever's been put up here,
                  // then the fixed lock + settings.
                  Row(
                    children: [
                      const Icon(
                        Icons.arrow_back_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          context.l10n.showTitleE2,
                          style: AppText.caption.copyWith(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      icons(_top),
                      const SizedBox(width: 4),
                      const Icon(
                        Icons.lock_open_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                      const SizedBox(width: 8),
                      const Icon(
                        Icons.settings_rounded,
                        size: 16,
                        color: Colors.white,
                      ),
                    ],
                  ),
                  const Spacer(),
                  Row(
                    children: [
                      if (_left.isNotEmpty) group(_left),
                      const Spacer(),
                      if (_right.isNotEmpty) group(_right),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _card(ControlSlot slot) {
    final ids = _cfg.forSlot(slot);
    if (ids.isEmpty) {
      return SettingsCard(
        children: [
          Builder(
            builder: (ctx) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 18),
              child: Center(
                child: Text(
                  slot == ControlSlot.hidden
                      ? context.l10n.everyControlIsOnABar
                      : context.l10n.nothingHereMoveControl,
                  textAlign: TextAlign.center,
                  style: AppText.caption.copyWith(
                    color: SettingsPresentation.subtitleColor(ctx),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    // Hidden has no meaningful order, so it doesn't get drag handles.
    if (slot == ControlSlot.hidden) {
      return SettingsCard(
        children: [for (final id in ids) _row(id, slot, null)],
      );
    }
    return SettingsCard(
      children: [
        ReorderableListView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          onReorderItem: (f, t) => _reorder(ids, f, t),
          children: [
            for (var i = 0; i < ids.length; i++) _row(ids[i], slot, i),
          ],
        ),
      ],
    );
  }

  Widget _row(String id, ControlSlot slot, int? index) {
    final c = controlById(id)!;
    final hidden = slot == ControlSlot.hidden;
    return Builder(
      key: ValueKey('${slot.name}_$id'),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final secondary = SettingsPresentation.subtitleColor(ctx);
        final chevron = SettingsPresentation.chevronColor(ctx);
        final tint = hidden ? secondary : scheme.onSurface;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              if (index != null)
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      size: 19,
                      color: chevron,
                    ),
                  ),
                )
              else
                const SizedBox(width: 29),
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: SettingsPresentation.iconBadgeFill(ctx),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  c.icon,
                  size: 20,
                  color: hidden
                      ? secondary
                      : SettingsPresentation.iconBadgeForeground(ctx),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  c.label,
                  style: AppText.headline.copyWith(
                    color: tint,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (c.pinned)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Text(
                    context.l10n.pinned,
                    style: AppText.caption.copyWith(
                      color: chevron,
                      fontSize: 12,
                    ),
                  ),
                ),
              _moveMenu(ctx, id, slot, c.pinned),
            ],
          ),
        );
      },
    );
  }

  /// Four destinations means the old "send it to the other side" arrow no
  /// longer says enough, so each row picks its slot explicitly.
  Widget _moveMenu(BuildContext ctx, String id, ControlSlot from, bool pinned) {
    // A pinned control can go anywhere except away — it's the route back to
    // everything in Hidden.
    final options = [
      for (final s in ControlSlot.values)
        if (s != from && !(pinned && s == ControlSlot.hidden)) s,
    ];
    final topFull = _top.length >= PlayerControlsConfig.maxTop;
    final scheme = Theme.of(ctx).colorScheme;
    final secondary = SettingsPresentation.subtitleColor(ctx);
    return PopupMenuButton<ControlSlot>(
      tooltip: context.l10n.move,
      color: SettingsPresentation.sheetColor(ctx),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: SettingsPresentation.borderColor(ctx)),
      ),
      onSelected: (s) => _moveTo(id, s),
      itemBuilder: (c) => [
        for (final s in options)
          // A full top bar is offered greyed out rather than dropped from the
          // menu — "Top bar (full)" explains itself; a missing row doesn't.
          PopupMenuItem<ControlSlot>(
            value: s,
            height: 42,
            enabled: !(s == ControlSlot.top && topFull),
            child: Text(
              s == ControlSlot.top && topFull
                  ? context.l10n.topBarFull(s.label)
                  : s.label,
              style: AppText.body.copyWith(
                color: s == ControlSlot.top && topFull
                    ? SettingsPresentation.chevronColor(ctx)
                    : scheme.onSurface,
                fontSize: 13.5,
              ),
            ),
          ),
      ],
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: SettingsPresentation.iconBadgeFill(ctx),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                context.l10n.move,
                style: AppText.caption.copyWith(
                  color: secondary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Icon(Icons.expand_more_rounded, size: 16, color: secondary),
            ],
          ),
        ),
      ),
    );
  }
}
