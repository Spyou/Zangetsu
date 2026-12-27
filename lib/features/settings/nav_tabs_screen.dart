import '../../core/ui/settings_search_target.dart';
import 'settings_scaffold.dart';
import 'settings_page_sections.dart';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/di/injector.dart';
import '../../core/mode/content_mode.dart';
import '../../core/mode/content_mode_cubit.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/ui/liquid_nav_glass.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import '../../core/zmode/zmode_prefs.dart';
import '../../l10n/ui_strings.dart';
import '../shell/dock_icons.dart';
import '../shell/mode_bar.dart' show iconForMode;
import '../shell/pill_dock.dart';

/// Choose which tabs the bottom bar shows, and in what order.
///
/// Laid out like `PlayerControlsScreen` — a live miniature on top, then the
/// lists — for the same reason: editing a list of names and guessing what the
/// bar ends up looking like is the part that doesn't work.
class NavTabsScreen extends StatefulWidget {
  const NavTabsScreen({super.key});

  @override
  State<NavTabsScreen> createState() => _NavTabsScreenState();
}

class _NavTabsScreenState extends State<NavTabsScreen> {
  NavPrefs get _prefs => sl<NavPrefs>();

  late List<DockTab> _shown = List.of(_prefs.tabs);

  List<DockTab> get _hidden => [
    for (final t in DockTab.values)
      if (!_shown.contains(t)) t,
  ];

  bool get _canRemove => _shown.length > NavPrefs.minTabs;
  bool get _canAdd => _shown.length < NavPrefs.maxTabs;

  late DockTab _start = _prefs.startTab;
  late bool _keepDockExpanded = _prefs.keepDockExpanded;
  late NavBarStyle _style = _prefs.style;
  late bool _pillHaptics = _prefs.pillHaptics;
  late double _glassTint = _prefs.glassTint;
  late GlassQuality _glassQuality = _prefs.glassQuality;
  late bool _glassBlurEnabled = _prefs.glassBlurEnabled;
  late double _glassVisibility = _prefs.glassVisibility;

  /// The centre button is drawn from a real [DockTab]'s slot count, so it has
  /// to be mirrored here too: it is always on the bar and never editable.
  bool get _hasSwitcher => ZModePrefs.enabled;

  Future<void> _save() => _prefs.setTabs(_shown);

  Future<void> _setStart(DockTab t) async {
    setState(() => _start = t);
    await _prefs.setStartTab(t);
  }

  Future<void> _setKeepDockExpanded(bool value) async {
    setState(() => _keepDockExpanded = value);
    await _prefs.setKeepDockExpanded(value);
    if (mounted) {
      // The app-bar Reset action reads the persisted preference too.
      setState(() => _keepDockExpanded = _prefs.keepDockExpanded);
    }
  }

  Future<void> _setPillHaptics(bool value) async {
    setState(() => _pillHaptics = value);
    await _prefs.setPillHaptics(value);
  }

  Future<void> _setStyle(NavBarStyle value) async {
    setState(() => _style = value);
    await _prefs.setStyle(value);
  }

  Future<void> _saveGlassTint(double value) => _prefs.setGlassTint(value);

  Future<void> _setGlassQuality(GlassQuality value) async {
    setState(() => _glassQuality = value);
    await _prefs.setGlassQuality(value);
  }

  Future<void> _setGlassBlurEnabled(bool value) async {
    setState(() => _glassBlurEnabled = value);
    await _prefs.setGlassBlurEnabled(value);
  }

  Future<void> _resetGlassTint() async {
    setState(() => _glassTint = NavPrefs.defaultGlassTint);
    await _prefs.setGlassTint(NavPrefs.defaultGlassTint);
  }

  void _remove(DockTab t) {
    if (t.isPinned || !_canRemove) return;
    setState(() => _shown.remove(t));
    _save();
    // Dropping the landing tab would leave the picker with nothing checked
    // until the next launch re-resolved it. Move it now, visibly.
    if (_start == t) _setStart(_shown.first);
  }

  void _add(DockTab t) {
    if (!_canAdd) return;
    // Insert before the pinned tab so Profile stays at the end, where the
    // thumb expects it.
    final pinnedAt = _shown.indexWhere((x) => x.isPinned);
    setState(() => _shown.insert(pinnedAt < 0 ? _shown.length : pinnedAt, t));
    _save();
  }

  /// [ReorderableListView.onReorderItem] hands back a newIndex already
  /// adjusted for the removed row, so there's no off-by-one fixup to do here.
  void _reorder(int oldIndex, int newIndex) {
    setState(() {
      final t = _shown.removeAt(oldIndex);
      _shown.insert(newIndex, t);
    });
    _save();
  }

  Future<void> _reset() async {
    await _prefs.reset();
    if (!mounted) return;
    setState(() {
      _shown = List.of(_prefs.tabs);
      _start = _prefs.startTab;
      _keepDockExpanded = _prefs.keepDockExpanded;
      _style = _prefs.style;
      _pillHaptics = _prefs.pillHaptics;
      _glassTint = _prefs.glassTint;
      _glassQuality = _prefs.glassQuality;
      _glassBlurEnabled = _prefs.glassBlurEnabled;
      _glassVisibility = _prefs.glassVisibility;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final hidden = _hidden;
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: l10n.navigationBar,
      actions: [
        Builder(
          builder: (ctx) {
            final accent = SettingsPresentation.accent(
              ctx,
              Theme.of(ctx).scaffoldBackgroundColor,
            );
            return TextButton(
              onPressed: _prefs.isDefault ? null : _reset,
              child: Text(
                l10n.reset,
                style: AppText.button.copyWith(
                  color: _prefs.isDefault
                      ? SettingsPresentation.chevronColor(ctx)
                      : accent,
                ),
              ),
            );
          },
        ),
      ],
      body: SettingsSearchList(
        padding: const EdgeInsets.fromLTRB(0, 8, 0, 32),
        children: [
          _preview(),
          const SizedBox(height: 8),
          SettingsSectionLabel(
            l10n.settingsNavigationStyle,
            first: true,
            searchId: 'settingsNavigationStyle',
          ),
          SettingsCard(
            children: [
              for (final style in NavBarStyle.values)
                Builder(
                  builder: (ctx) {
                    final cardBg = SettingsPresentation.cardColor(ctx);
                    final accent = SettingsPresentation.accent(ctx, cardBg);
                    final selected = _style == style;
                    return SettingsTile(
                      icon: switch (style) {
                        NavBarStyle.dock => Icons.dock_rounded,
                        NavBarStyle.liquid => Icons.blur_on_rounded,
                        NavBarStyle.pill => Icons.toggle_on_outlined,
                      },
                      iconAccent: selected,
                      title: switch (style) {
                        NavBarStyle.dock => 'Dock',
                        NavBarStyle.liquid => 'Liquid glass',
                        NavBarStyle.pill => 'Material3 pill',
                      },
                      trailing: Icon(
                        selected
                            ? Icons.radio_button_checked_rounded
                            : Icons.radio_button_unchecked_rounded,
                        color: selected
                            ? accent
                            : SettingsPresentation.chevronColor(ctx),
                      ),
                      onTap: () => _setStyle(style),
                    );
                  },
                ),
              if (_style == NavBarStyle.pill)
                SettingsTile(
                  icon: Icons.vibration_rounded,
                  title: l10n.pillVibrate,
                  subtitle: l10n.pillVibrateSubtitle,
                  onTap: () => _setPillHaptics(!_pillHaptics),
                  trailing: Switch.adaptive(
                    key: const ValueKey('pill-haptics-switch'),
                    value: _pillHaptics,
                    onChanged: _setPillHaptics,
                  ),
                ),
              if (_style == NavBarStyle.liquid)
                SettingsAnchoredRow(
                  id: 'settingsGlassTint',
                  child: _glassTintControl(),
                ),
            ],
          ),
          if (_style == NavBarStyle.liquid) ...[
            SettingsSectionLabel(
              l10n.settingsGlassQuality,
              searchId: 'settingsGlassQuality',
            ),
            SettingsCard(
              children: [
                for (final quality in [
                  GlassQuality.premium,
                  GlassQuality.standard,
                ])
                  Builder(
                    builder: (ctx) {
                      final cardBg = SettingsPresentation.cardColor(ctx);
                      final accent = SettingsPresentation.accent(ctx, cardBg);
                      final selected = _glassQuality == quality;
                      return SettingsTile(
                        icon: _glassQualityIcon(quality),
                        iconAccent: selected,
                        title: _glassQualityTitle(quality),
                        subtitle: _glassQualitySubtitle(quality),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (quality == NavPrefs.defaultGlassQuality) ...[
                              Text(
                                'Default',
                                style: AppText.caption.copyWith(
                                  color: SettingsPresentation.subtitleColor(
                                    ctx,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                            ],
                            Icon(
                              selected
                                  ? Icons.radio_button_checked_rounded
                                  : Icons.radio_button_unchecked_rounded,
                              color: selected
                                  ? accent
                                  : SettingsPresentation.chevronColor(ctx),
                            ),
                          ],
                        ),
                        onTap: () => _setGlassQuality(quality),
                      );
                    },
                  ),
                SettingsTile(
                  icon: Icons.blur_on_rounded,
                  searchId: 'settingsGlassBlur',
                  title: l10n.settingsGlassBlur,
                  subtitle: 'Softens artwork behind the liquid navbar',
                  onTap: () => _setGlassBlurEnabled(!_glassBlurEnabled),
                  trailing: Switch.adaptive(
                    key: const ValueKey('glass-blur-switch'),
                    value: _glassBlurEnabled,
                    onChanged: _setGlassBlurEnabled,
                  ),
                ),
                SettingsAnchoredRow(
                  id: 'settingsNavVisibility',
                  child: _glassVisibilityControl(),
                ),
              ],
            ),
          ],
          SettingsSectionLabel(
            // The cap is visible before you hit it, rather than discovered as
            // a greyed-out button.
            l10n.navTabsOnBar(_shown.length, NavPrefs.maxTabs),
          ),
          SettingsCard(
            children: [
              ReorderableListView(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                buildDefaultDragHandles: false,
                onReorderItem: _reorder,
                children: [
                  for (var i = 0; i < _shown.length; i++)
                    _row(_shown[i], index: i),
                ],
              ),
              // Listed but not editable: it explains the sixth icon in the
              // preview, which otherwise looks like the count is wrong.
              if (_hasSwitcher) _switcherRow(),
            ],
          ),
          SettingsSectionLabel(
            _style == NavBarStyle.liquid
                ? 'Navigation behaviour'
                : l10n.navDockBehavior,
          ),
          SettingsCard(
            children: [
              SettingsTile(
                icon: Icons.unfold_more_rounded,
                searchId: 'keepDockExpanded',
                title: _style == NavBarStyle.liquid
                    ? 'Keep navigation expanded'
                    : l10n.keepDockExpanded,
                subtitle: _style == NavBarStyle.liquid
                    ? 'Keep tabs and labels visible while scrolling'
                    : l10n.keepDockExpandedSubtitle,
                onTap: () => _setKeepDockExpanded(!_keepDockExpanded),
                trailing: Switch.adaptive(
                  key: const ValueKey('keep-dock-expanded-switch'),
                  value: _keepDockExpanded,
                  onChanged: _setKeepDockExpanded,
                ),
              ),
            ],
          ),
          SettingsSectionLabel(l10n.navTabsOpensOn, searchId: 'navTabsOpensOn'),
          SettingsCard(children: [for (final t in _shown) _startRow(t)]),
          SettingsSectionLabel(l10n.navTabsNotShown),
          SettingsCard(
            children: hidden.isEmpty
                ? [
                    Builder(
                      builder: (ctx) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 18),
                        child: Center(
                          child: Text(
                            l10n.navTabsEveryTabOnBar,
                            style: AppText.caption.copyWith(
                              color: SettingsPresentation.subtitleColor(ctx),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ]
                : [for (final t in hidden) _row(t)],
          ),
          Builder(
            builder: (ctx) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 14, 20, 0),
              child: Text(
                l10n.navTabsHelp(NavPrefs.minTabs, NavPrefs.maxTabs),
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

  /// The dock as it will actually look — same frosted capsule, same glyphs,
  /// same outline→fill active state, redrawn as you edit.
  Widget _preview() => Builder(
    builder: (ctx) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: BoxDecoration(
          color: SettingsPresentation.cardColor(ctx),
          borderRadius: BorderRadius.circular(22),
        ),
        height: 104,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: switch (_style) {
              NavBarStyle.dock => _dockPreview(),
              NavBarStyle.liquid => _liquidPreview(),
              NavBarStyle.pill => _pillPreview(),
            },
          ),
        ),
      ),
    ),
  );

  Widget _glassVisibilityControl() {
    return Builder(
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final cardBg = SettingsPresentation.cardColor(ctx);
        final accent = SettingsPresentation.accent(ctx, cardBg);
        final secondary = SettingsPresentation.subtitleColor(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.settingsNavVisibility,
                      style: AppText.headline.copyWith(
                        color: scheme.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      _glassVisibility == 0
                          ? 'Off (default)'
                          : '${(_glassVisibility * 100).round()}%',
                      style: AppText.caption.copyWith(
                        color: accent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Darkens the whole glass background for clearer icons.',
                style: AppText.body.copyWith(color: secondary, fontSize: 13),
              ),
              Slider(
                key: const ValueKey('glass-visibility-slider'),
                value: _glassVisibility,
                divisions: 20,
                label: _glassVisibility == 0
                    ? 'Off'
                    : '${(_glassVisibility * 100).round()}%',
                onChanged: (value) => setState(() => _glassVisibility = value),
                onChangeEnd: (value) async {
                  await _prefs.setGlassVisibility(value);
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _dockPreview() => ClipRRect(
    borderRadius: BorderRadius.circular(20),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 7),
        decoration: BoxDecoration(
          color: AppColors.surface.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
        ),
        child: Row(
          children: [
            for (final t in _shown.take(_shown.length ~/ 2))
              Expanded(child: _previewItem(t, t == _start)),
            if (_hasSwitcher) _previewFab(),
            for (final t in _shown.skip(_shown.length ~/ 2))
              Expanded(child: _previewItem(t, t == _start)),
          ],
        ),
      ),
    ),
  );

  /// The real bar, scaled to fit. Not tappable, and without the space it keeps
  /// for the gesture bar.
  Widget _pillPreview() => IgnorePointer(
    child: MediaQuery.removePadding(
      context: context,
      removeBottom: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 360,
          child: PillDock(
            tabs: _shown,
            active: _start,
            iconBuilder: (tab, {required selected, required color}) {
              final glyph = dockGlyphFor(tab);
              return glyph == null
                  ? Icon(_iconFor(tab, selected), size: 23, color: color)
                  : DockIcon(glyph, color: color, filled: selected);
            },
            onSelected: (_) {},
            reserveModes: false,
            mode: _hasSwitcher
                ? (sl.isRegistered<ContentModeCubit>()
                      ? sl<ContentModeCubit>().state
                      : ContentMode.anime, ZModePrefs.streamKind)
                : null,
          ),
        ),
      ),
    ),
  );

  Widget _liquidPreview() {
    final glass = liquidNavGlassSettings(
      _glassTint,
      extraBlur: _glassBlurEnabled,
      glassVisibility: _glassVisibility,
    );
    return Row(
      children: [
        Expanded(
          child: GlassTabBar.bottom(
            tabs: [
              for (final tab in _shown)
                GlassTab(
                  icon: _liquidPreviewIcon(tab, selected: false),
                  activeIcon: _liquidPreviewIcon(tab, selected: true),
                  label: tab.localizedLabel(context),
                ),
            ],
            selectedIndex: _shown.indexOf(_start).clamp(0, _shown.length - 1),
            onTabSelected: (_) {},
            horizontalPadding: 4,
            verticalPadding: 4,
            barHeight: 48,
            barBorderRadius: 24,
            tabPadding: EdgeInsets.zero,
            iconSize: 16,
            labelFontSize: 8,
            quality: _glassQuality,
            backgroundQuality: _glassQuality,
            settings: glass,
            indicatorColor: AppColors.accent.withValues(alpha: 0.14),
            selectedIconColor: AppColors.accent,
            unselectedIconColor: AppColors.textPrimary,
            selectedLabelColor: AppColors.textPrimary,
            unselectedLabelColor: AppColors.textSecondary,
            indicatorExpansion: const EdgeInsets.symmetric(
              horizontal: 4,
              vertical: 4,
            ),
            magnification: 1.02,
          ),
        ),
        if (_hasSwitcher) ...[
          const SizedBox(width: 6),
          GlassButton(
            icon: const Icon(Icons.menu_rounded),
            label: 'Change content mode',
            onTap: () {},
            width: 42,
            height: 42,
            quality: _glassQuality,
            settings: glass,
            isStationary: true,
          ),
        ],
      ],
    );
  }

  Widget _liquidPreviewIcon(DockTab tab, {required bool selected}) {
    final color = selected ? AppColors.accent : AppColors.textPrimary;
    final glyph = dockGlyphFor(tab);
    return glyph == null
        ? Icon(_iconFor(tab, selected), size: 16, color: color)
        : DockIcon(glyph, color: color, filled: selected, size: 16);
  }

  IconData _glassQualityIcon(GlassQuality quality) =>
      quality == GlassQuality.premium
      ? Icons.auto_awesome_rounded
      : Icons.speed_rounded;

  String _glassQualityTitle(GlassQuality quality) =>
      quality == GlassQuality.premium ? 'Premium' : 'Standard';

  String _glassQualitySubtitle(GlassQuality quality) =>
      quality == GlassQuality.premium
      ? 'Most detailed glass effect'
      : 'Lighter effect for smoother scrolling';

  Widget _glassTintControl() {
    return Builder(
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final cardBg = SettingsPresentation.cardColor(ctx);
        final accent = SettingsPresentation.accent(ctx, cardBg);
        final secondary = SettingsPresentation.subtitleColor(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      context.l10n.settingsGlassTint,
                      style: AppText.headline.copyWith(
                        color: scheme.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (_glassTint == NavPrefs.defaultGlassTint)
                    Text(
                      'Default',
                      style: AppText.caption.copyWith(color: secondary),
                    )
                  else
                    TextButton(
                      onPressed: _resetGlassTint,
                      child: const Text('Reset'),
                    ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Adjust the tab bar and mode button together.',
                style: AppText.body.copyWith(color: secondary, fontSize: 13),
              ),
              const SizedBox(height: 8),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  height: 50,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      const inset = 15.0;
                      final trackWidth = constraints.maxWidth - inset * 2;
                      final defaultX =
                          inset + trackWidth * NavPrefs.defaultGlassTint;
                      return Stack(
                        children: [
                          Positioned(
                            left: (defaultX - 20).clamp(
                              0,
                              constraints.maxWidth - 40,
                            ),
                            top: 0,
                            child: Text(
                              'Default',
                              style: AppText.caption.copyWith(
                                color: secondary,
                                fontSize: 9,
                              ),
                            ),
                          ),
                          Positioned(
                            left: inset,
                            right: inset,
                            top: 24,
                            child: Container(
                              height: 4,
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  colors: [Colors.white, Colors.black],
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                          ),
                          Positioned(
                            left: defaultX - 1,
                            top: 18,
                            child: Container(
                              width: 2,
                              height: 16,
                              decoration: BoxDecoration(
                                color: secondary,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                          Positioned.fill(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                trackHeight: 4,
                                activeTrackColor: Colors.transparent,
                                inactiveTrackColor: Colors.transparent,
                                thumbColor: accent,
                                overlayColor: accent.withValues(alpha: 0.12),
                              ),
                              child: Slider(
                                value: _glassTint,
                                semanticFormatterCallback: (value) =>
                                    '${(value * 100).round()}% black tint',
                                onChanged: (value) =>
                                    setState(() => _glassTint = value),
                                onChangeEnd: _saveGlassTint,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
              const SizedBox(height: 2),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'White',
                    style: AppText.caption.copyWith(
                      color: secondary,
                      fontSize: 11,
                    ),
                  ),
                  Text(
                    'Black',
                    style: AppText.caption.copyWith(
                      color: secondary,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _previewItem(DockTab t, bool active) {
    final color = active ? AppColors.accent : AppColors.textSecondary;
    final glyph = dockGlyphFor(t);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 19,
          child: Center(
            child: glyph != null
                ? DockIcon(glyph, color: color, filled: active, size: 18)
                : Icon(_iconFor(t, active), size: 18, color: color),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          t.localizedLabel(context),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 8,
            letterSpacing: 0.1,
            color: color,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ],
    );
  }

  /// The mode switcher, at the preview's scale. Static: this screen edits the
  /// bar, not the mode, so tapping it here would be a trap.
  Widget _previewFab() {
    final mode = sl.isRegistered<ContentModeCubit>()
        ? sl<ContentModeCubit>().state
        : ContentMode.anime;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3),
      child: Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: AppColors.accent,
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(
          iconForMode(mode, ZModePrefs.streamKind),
          color: Colors.white,
          size: 15,
        ),
      ),
    );
  }

  Widget _switcherRow() {
    final l10n = context.l10n;
    final mode = sl.isRegistered<ContentModeCubit>()
        ? sl<ContentModeCubit>().state
        : ContentMode.anime;
    return Builder(
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final cardBg = SettingsPresentation.cardColor(ctx);
        final accent = SettingsPresentation.accent(ctx, cardBg);
        final secondary = SettingsPresentation.subtitleColor(ctx);
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Row(
            children: [
              const SizedBox(width: 28),
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  iconForMode(mode, ZModePrefs.streamKind),
                  size: 20,
                  color: accent,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.navTabsSwitcher,
                      style: AppText.headline.copyWith(
                        color: scheme.onSurface,
                        fontSize: 15.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      l10n.navTabsSwitcherWhy,
                      style: AppText.body.copyWith(
                        color: secondary,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 8),
                child: Text(
                  l10n.pinned,
                  style: AppText.caption.copyWith(
                    color: SettingsPresentation.chevronColor(ctx),
                    fontSize: 12,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _startRow(DockTab t) {
    final chosen = t == _start;
    final glyph = dockGlyphFor(t);
    return Builder(
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final cardBg = SettingsPresentation.cardColor(ctx);
        final accent = SettingsPresentation.accent(ctx, cardBg);
        final tint = chosen
            ? accent
            : SettingsPresentation.iconBadgeForeground(ctx);
        return InkWell(
          onTap: chosen ? null : () => _setStart(t),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: chosen
                        ? accent.withValues(alpha: 0.15)
                        : SettingsPresentation.iconBadgeFill(ctx),
                    shape: BoxShape.circle,
                  ),
                  child: glyph != null
                      ? DockIcon(glyph, color: tint, filled: chosen, size: 20)
                      : Icon(_iconFor(t, chosen), size: 20, color: tint),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    t.localizedLabel(ctx),
                    style: AppText.headline.copyWith(
                      color: chosen
                          ? scheme.onSurface
                          : SettingsPresentation.subtitleColor(ctx),
                      fontSize: 15.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (chosen) Icon(Icons.check_rounded, size: 20, color: accent),
              ],
            ),
          ),
        );
      },
    );
  }

  IconData _iconFor(DockTab t, bool active) => switch (t) {
    DockTab.downloads =>
      active ? Icons.download_rounded : Icons.download_outlined,
    DockTab.history => active ? Icons.history_rounded : Icons.history_outlined,
    _ => active ? Icons.person_rounded : Icons.person_outline_rounded,
  };

  Widget _row(DockTab t, {int? index}) {
    final l10n = context.l10n;
    final onBar = index != null;
    final glyph = dockGlyphFor(t);
    return Builder(
      key: ValueKey('${onBar ? 'on' : 'off'}_${t.name}'),
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final secondary = SettingsPresentation.subtitleColor(ctx);
        final tint = onBar
            ? SettingsPresentation.iconBadgeForeground(ctx)
            : secondary;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              if (onBar)
                ReorderableDragStartListener(
                  index: index,
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(end: 10),
                    child: Icon(
                      Icons.drag_indicator_rounded,
                      size: 19,
                      color: SettingsPresentation.chevronColor(ctx),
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
                  shape: BoxShape.circle,
                ),
                child: glyph != null
                    ? DockIcon(glyph, color: tint, size: 20)
                    : Icon(_iconFor(t, false), size: 20, color: tint),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Text(
                  t.localizedLabel(ctx),
                  style: AppText.headline.copyWith(
                    color: onBar ? scheme.onSurface : secondary,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (t.isPinned)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Text(
                    l10n.pinned,
                    style: AppText.caption.copyWith(
                      color: SettingsPresentation.chevronColor(ctx),
                      fontSize: 12,
                    ),
                  ),
                )
              else
                _action(ctx, t, onBar),
            ],
          ),
        );
      },
    );
  }

  Widget _action(BuildContext ctx, DockTab t, bool onBar) {
    final l10n = context.l10n;
    final enabled = onBar ? _canRemove : _canAdd;
    final cardBg = SettingsPresentation.cardColor(ctx);
    final accent = SettingsPresentation.accent(ctx, cardBg);
    final secondary = SettingsPresentation.subtitleColor(ctx);
    final chevron = SettingsPresentation.chevronColor(ctx);
    return IconButton(
      visualDensity: VisualDensity.compact,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
      tooltip: onBar
          ? (enabled
                ? l10n.navTabsRemove
                : l10n.navTabsKeepMinTabs(NavPrefs.minTabs))
          : (enabled ? l10n.navTabsAdd : l10n.navTabsBarFull),
      icon: Icon(
        onBar
            ? Icons.remove_circle_outline_rounded
            : Icons.add_circle_outline_rounded,
        size: 20,
        color: enabled
            ? (onBar ? secondary : accent)
            : chevron.withValues(alpha: 0.45),
      ),
      onPressed: enabled ? () => onBar ? _remove(t) : _add(t) : null,
    );
  }
}
