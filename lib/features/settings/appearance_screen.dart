import 'package:flutter/material.dart';
import 'package:fluttertoast/fluttertoast.dart';
import '../../core/ui/glass_prefs.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import '../../core/theme/app_colors.dart';
import '../../core/tv/tv_adapt.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/app_toast.dart';
import '../../core/theme/app_font_prefs.dart';
import '../../core/theme/theme_controller.dart';
import '../../core/di/injector.dart';
import '../../core/profiles/viewer_profile.dart';
import '../../l10n/l10n.dart';
import '../../core/ui/animation_prefs.dart';
import '../../core/ui/detail_prefs.dart';
import 'settings_controls.dart';
import 'settings_scaffold.dart';

/// Theme and colour: accent as preview cards (+ a Custom colour picker), the
/// pure-black AMOLED toggle, the adaptive poster tint, the app font and how
/// lists animate.
///
/// The app icon, splash and Home banner pickers used to live at the bottom of
/// this page, below four other sections. They answer a different question —
/// which face the app wears — so they have their own page now
/// ([AppFaceScreen]); nothing about what they do changed in the move.
class AppearanceScreen extends StatefulWidget {
  const AppearanceScreen({super.key, this.interfaceOptions = false});

  final bool interfaceOptions;

  @override
  State<AppearanceScreen> createState() => _AppearanceScreenState();
}

class _AppearanceScreenState extends State<AppearanceScreen> {
  /// Android 12+ only. Resolved once; the row stays hidden everywhere else
  /// rather than showing a switch that couldn't do anything.
  bool _wallpaperSupported = false;

  @override
  void initState() {
    super.initState();
    ThemeController.supported().then((ok) {
      if (mounted) setState(() => _wallpaperSupported = ok);
    });
  }

  bool get _accentIsCustom => !ThemeController.accentPresets.any(
    (p) => p.$2.toARGB32() == AppColors.accent.toARGB32(),
  );

  Future<void> _pickCustom() async {
    final result = useMobileSettings
        ? await _showColourPicker(
            title: context.l10n.customColour,
            initial: AppColors.accent,
          )
        : await _showBackgroundPicker(forAccent: true);
    if (result != null) {
      await _updateProfileTheme(accentColor: result.toARGB32());
    }
  }

  /// The accent colour wheel. (The background has its own picker below —
  /// the wheel's brightness track cannot be capped.)
  Future<Color?> _showColourPicker({
    required String title,
    required Color initial,
  }) {
    var temp = initial;
    return showDialog<Color>(
      context: context,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final sheetBg = useMobileSettings
            ? SettingsPresentation.sheetColor(ctx)
            : AppColors.surface;
        final accent = useMobileSettings
            ? SettingsPresentation.accent(ctx, sheetBg)
            : AppColors.accent;
        final muted = useMobileSettings
            ? SettingsPresentation.subtitleColor(ctx)
            : AppColors.textSecondary;
        return AlertDialog(
          backgroundColor: sheetBg,
          title: Text(
            title,
            style: AppText.headline.copyWith(
              color: useMobileSettings
                  ? scheme.onSurface
                  : AppColors.textPrimary,
            ),
          ),
          content: SingleChildScrollView(
            child: ColorPicker(
              pickerColor: temp,
              onColorChanged: (c) => temp = c,
              enableAlpha: false,
              displayThumbColor: true,
              paletteType: PaletteType.hueWheel,
              labelTypes: const [],
              pickerAreaBorderRadius: BorderRadius.circular(12),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(context.l10n.cancel, style: TextStyle(color: muted)),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, temp),
              child: Text(context.l10n.apply, style: TextStyle(color: accent)),
            ),
          ],
        );
      },
    );
  }

  /// Background picker: sliders instead of the wheel, whose brightness track
  /// paints the whole range no matter what. Here the slider simply ends at
  /// [ThemeController.maxBackgroundValue] — the top IS the readable maximum,
  /// so nothing the picker offers gets silently darkened afterwards.
  ///
  /// TV also picks the accent here ([forAccent], full brightness): a remote
  /// can't drag the wheel.
  Future<Color?> _showBackgroundPicker({bool forAccent = false}) {
    final maxValue = forAccent ? 1.0 : ThemeController.maxBackgroundValue;
    var hsv = HSVColor.fromColor(forAccent ? AppColors.accent : AppColors.bg);
    if (hsv.value > maxValue) {
      hsv = hsv.withValue(maxValue);
    }

    String hueName(double h) => const [
      'Red',
      'Orange',
      'Yellow',
      'Lime',
      'Green',
      'Teal',
      'Cyan',
      'Azure',
      'Blue',
      'Indigo',
      'Violet',
      'Magenta',
    ][((h % 360) / 30).floor() % 12];
    String satName(double s) => s < 0.15
        ? 'Muted'
        : s < 0.45
        ? 'Soft'
        : s < 0.75
        ? 'Rich'
        : 'Full';
    String brightName(double v) => v < 0.14
        ? 'Dim'
        : v < 0.28
        ? 'Soft'
        : v < 0.4
        ? 'Deep'
        : 'Max';

    return showDialog<Color>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final colour = hsv.toColor();
          final scheme = Theme.of(ctx).colorScheme;
          final sheetBg = useMobileSettings
              ? SettingsPresentation.sheetColor(ctx)
              : AppColors.surface;
          final onSheet = useMobileSettings
              ? scheme.onSurface
              : const Color(0xFFE9E9EF);
          final muted = useMobileSettings
              ? SettingsPresentation.subtitleColor(ctx)
              : AppColors.textSecondary;
          final accent = useMobileSettings
              ? SettingsPresentation.accent(ctx, sheetBg)
              : AppColors.accent;
          final border = useMobileSettings
              ? SettingsPresentation.borderColor(ctx)
              : AppColors.hairline;

          Widget trackRow(
            String label,
            String valueLabel,
            List<Color> gradient,
            double value,
            double max,
            HSVColor Function(double) apply,
          ) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    label,
                    style: AppText.body.copyWith(
                      color: onSheet,
                      fontWeight: FontWeight.w600,
                      fontSize: 12.5,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    valueLabel,
                    style: AppText.caption.copyWith(color: muted),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 34,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: useMobileSettings ? 11 : 17,
                      ),
                      child: Container(
                        height: 12,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          gradient: LinearGradient(colors: gradient),
                          border: Border.all(color: border),
                        ),
                      ),
                    ),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 12,
                        activeTrackColor: Colors.transparent,
                        inactiveTrackColor: Colors.transparent,
                        // The overlay is the only focus mark a TV remote gets.
                        overlayShape: useMobileSettings
                            ? SliderComponentShape.noOverlay
                            : const RoundSliderOverlayShape(overlayRadius: 17),
                        overlayColor: useMobileSettings
                            ? null
                            : Colors.white.withValues(alpha: 0.45),
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 11,
                          elevation: 5,
                        ),
                        thumbColor: Colors.white,
                      ),
                      child: tvSlider(
                        context,
                        Slider(
                          value: value,
                          max: max,
                          onChanged: (v) =>
                              setDialogState(() => hsv = apply(v)),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 17),
            ],
          );

          return Dialog(
            backgroundColor: sheetBg,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(26),
              side: useMobileSettings
                  ? BorderSide(color: border)
                  : BorderSide.none,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 12),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      forAccent
                          ? context.l10n.customColour
                          : 'Background colour',
                      style: AppText.headline.copyWith(color: onSheet),
                    ),
                    const SizedBox(height: 16),
                    // A Stack, not `color` + `gradient` in one BoxDecoration:
                    // when a gradient is present Flutter ignores the colour, so
                    // the preview would stay the dialog's surface colour.
                    Container(
                      height: 88,
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: colour,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: border),
                      ),
                      child: Stack(
                        children: [
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topLeft,
                                  end: Alignment.centerRight,
                                  colors: [
                                    Colors.white.withValues(alpha: 0.14),
                                    Colors.transparent,
                                  ],
                                  stops: const [0, 0.42],
                                ),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 10,
                            bottom: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: Text(
                                '${hueName(hsv.hue)} · preview',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 20),
                    trackRow(
                      'Hue',
                      hueName(hsv.hue),
                      const [
                        Color(0xFFF43F5E),
                        Color(0xFFF59E0B),
                        Color(0xFF84CC16),
                        Color(0xFF10B981),
                        Color(0xFF06B6D4),
                        Color(0xFF3B82F6),
                        Color(0xFF8B5CF6),
                        Color(0xFFEC4899),
                        Color(0xFFF43F5E),
                      ],
                      hsv.hue,
                      360,
                      (v) => hsv.withHue(v),
                    ),
                    trackRow(
                      'Saturation',
                      satName(hsv.saturation),
                      [
                        HSVColor.fromAHSV(1, hsv.hue, 0, hsv.value).toColor(),
                        HSVColor.fromAHSV(1, hsv.hue, 1, hsv.value).toColor(),
                      ],
                      hsv.saturation,
                      1,
                      (v) => hsv.withSaturation(v),
                    ),
                    trackRow(
                      'Brightness',
                      forAccent
                          ? '${(hsv.value * 100).round()}%'
                          : brightName(hsv.value),
                      [
                        const Color(0xFF050507),
                        Color.lerp(Colors.black, colour, 0.55)!,
                        colour,
                      ],
                      hsv.value,
                      maxValue,
                      (v) => hsv.withValue(v),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => Navigator.pop(
                            ctx,
                            forAccent
                                ? AppColors.defaultAccent
                                : AppColors.defaultBg,
                          ),
                          child: Text('Reset', style: TextStyle(color: muted)),
                        ),
                        const Spacer(),
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(
                            context.l10n.cancel,
                            style: TextStyle(color: muted),
                          ),
                        ),
                        const SizedBox(width: 4),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor: accent,
                            foregroundColor: accent.computeLuminance() > .179
                                ? Colors.black
                                : Colors.white,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            textStyle: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          onPressed: () => Navigator.pop(ctx, hsv.toColor()),
                          child: Text(context.l10n.apply),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _pickBackground() async {
    if (_blockedByMaterialYou()) return;
    if (ThemeController.amoled) {
      showAppToast(context, 'Turn off Pure black background first');
      return;
    }
    final result = await _showBackgroundPicker();
    if (result == null) return;
    await ThemeController.setBackgroundColour(result);
    if (mounted) setState(() {});
  }

  Future<void> _updateProfileTheme({
    int? accentColor,
    bool? materialYou,
    bool? amoled,
  }) async {
    final profiles = sl<ViewerProfileStore>();
    await profiles.updateTheme(
      profiles.activeId,
      accentColor: accentColor,
      materialYou: materialYou,
      amoled: amoled,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final presets = ThemeController.accentPresets;
    final mobile = useMobileSettings;
    final options = <Widget>[
      if (!widget.interfaceOptions) ...[
        // ── Accent colour ─────────────────────────────────────────────────
        // The swatch strip stays exactly as it was, and stays first.
        SettingsSectionLabel(
          context.l10n.accentColour,
          first: true,
          searchId: 'accentColour',
        ),
        _blurb(context.l10n.accentColourBlurb),
        Opacity(
          // Dimmed while the wallpaper is choosing — the swatches still work,
          // and tapping one takes you back to picking by hand.
          opacity: ThemeController.materialYou ? 0.4 : 1,
          child: SizedBox(
            height: mobile ? 100 : 104,
            child: SettingsSearchList(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              clipBehavior: Clip.none,
              children: [
                for (final (name, color) in presets) ...[
                  _AccentCard(
                    name: name,
                    color: color,
                    selected:
                        !_accentIsCustom &&
                        AppColors.accent.toARGB32() == color.toARGB32(),
                    isDefault: ThemeController.isDefault(color),
                    onTap: () async {
                      if (_blockedByMaterialYou()) return;
                      await _updateProfileTheme(accentColor: color.toARGB32());
                    },
                  ),
                  const SizedBox(width: 10),
                ],
                SettingsSearchTarget.reveal(
                  context,
                  context.l10n.customColour,
                  (_) => _CustomCard(
                    selected: _accentIsCustom,
                    currentColor: AppColors.accent,
                    onTap: () {
                      if (_blockedByMaterialYou()) return;
                      _pickCustom();
                    },
                  ),
                  id: 'customColour',
                ),
              ],
            ),
          ),
        ),
        // ── Theme ─────────────────────────────────────────────────────────
        SettingsSectionLabel(context.l10n.theme),
        SettingsCard(
          children: [
            if (_wallpaperSupported)
              _switchTile(
                icon: Icons.palette_outlined,
                searchId: 'materialYou',
                title: context.l10n.materialYou,
                // Doubles as the hint that the strip above still works.
                subtitle: context.l10n.coloursFromYourWallpaper,
                value: ThemeController.materialYou,
                onChanged: (value) => _updateProfileTheme(materialYou: value),
              ),
            _switchTile(
              icon: Icons.dark_mode_outlined,
              searchId: 'pureBlackBackground',
              title: context.l10n.pureBlackBackground,
              subtitle: context.l10n.trueBlackForOLED,
              value: ThemeController.amoled,
              onChanged: (value) => _updateProfileTheme(amoled: value),
            ),
            SettingsTile(
              icon: Icons.format_color_fill_rounded,
              searchId: 'settingsBackgroundColour',
              title: mobile
                  ? context.l10n.settingsBackgroundColour
                  : 'Background colour',
              subtitle:
                  'Behind every screen; Home and Detail use the adaptive tint while it is on. Kept dark for readable text',
              subtitleMaxLines: null,
              trailing: Container(
                width: 22,
                height: 22,
                decoration: BoxDecoration(
                  color: AppColors.bg,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: mobile
                        ? Theme.of(
                            context,
                          ).colorScheme.onSurface.withValues(alpha: 0.14)
                        : AppColors.hairline,
                  ),
                ),
              ),
              onTap: _pickBackground,
            ),
            _switchTile(
              icon: Icons.auto_awesome_outlined,
              searchId: 'settingsAdaptiveColour',
              title: mobile
                  ? context.l10n.settingsAdaptiveColour
                  : 'Adaptive colour',
              subtitle:
                  'Tints the background of Home and Detail from the poster colour',
              value: ThemeController.adaptiveColour,
              onChanged: ThemeController.setAdaptiveColour,
              subtitleMaxLines: null,
            ),
            if (!mobile)
              _switchTile(
                icon: Icons.title_rounded,
                title: 'Title artwork',
                subtitle:
                    'Show the official title logo instead of plain text on Detail',
                value: ThemeController.titleLogo,
                onChanged: ThemeController.setTitleLogo,
                subtitleMaxLines: null,
              ),
          ],
        ),
      ],
      if (!mobile || widget.interfaceOptions) ...[
        SettingsSectionLabel(mobile ? context.l10n.font : 'Font'),
        SettingsCard(
          children: [
            if (mobile)
              _switchTile(
                searchId: 'titleArtwork',
                icon: Icons.title_rounded,
                title: context.l10n.settingsTitleArtwork,
                value: ThemeController.titleLogo,
                onChanged: ThemeController.setTitleLogo,
              ),
            SettingsTile(
              icon: Icons.text_fields_rounded,
              searchId: 'appFont',
              title: mobile ? context.l10n.settingsAppFont : 'App font',
              subtitle: mobile
                  ? AppFontPrefs.label
                  : 'Everything in the app is drawn in this',
              trailing: mobile
                  ? null
                  : Text(AppFontPrefs.label, style: AppText.caption),
              onTap: _pickFont,
            ),
          ],
        ),

        // ── Display ───────────────────────────────────────────────────────
        SettingsSectionLabel(context.l10n.display),
        SettingsCard(
          children: [
            _switchTile(
              icon: Icons.auto_awesome_motion_outlined,
              searchId: 'listAnimations',
              title: context.l10n.animateLists,
              subtitle: context.l10n.cardsFadeInAsYouScroll,
              value: AnimationPrefs.listAnimations,
              onChanged: AnimationPrefs.setListAnimations,
            ),
            // Only meaningful while the animation is on.
            if (AnimationPrefs.listAnimations)
              SettingsTile(
                icon: Icons.animation_outlined,
                searchId: 'animationStyle',
                title: context.l10n.animationStyle,
                subtitle: _animStyleBlurb(context),
                trailing: Text(
                  _animStyleName(context),
                  style: AppText.caption.copyWith(
                    color: mobile
                        ? SettingsPresentation.subtitleColor(context)
                        : null,
                  ),
                ),
                onTap: _pickAnimStyle,
              ),
            SettingsTile(
              icon: Icons.animation_outlined,
              searchId: 'listRemovalAnimation',
              title: context.l10n.listRemovalAnimation,
              subtitle: AnimationPrefs.fadeListRemovals
                  ? context.l10n.animFade
                  : context.l10n.animDisintegrate,
              onTap: _pickListRemovalAnimation,
            ),
            // Top bars and buttons only; the navbar has its own style setting.
            if (mobile) ...[
              _switchTile(
                icon: Icons.blur_on_rounded,
                searchId: 'glassBars',
                title: 'Liquid glass',
                subtitle: 'Off shows see-through bars and buttons, no blur',
                value: GlassPrefs.glass,
                onChanged: GlassPrefs.setGlass,
              ),
              SettingsTile(
                icon: Icons.vertical_align_top_rounded,
                searchId: 'floatingBar',
                title: 'App bar',
                subtitle: _barModeBlurb(GlassPrefs.barMode),
                trailing: Text(
                  _barModeName(GlassPrefs.barMode),
                  style: AppText.caption.copyWith(
                    color: SettingsPresentation.subtitleColor(context),
                  ),
                ),
                onTap: _pickBarMode,
              ),
            ],
          ],
        ),
        // ── Behaviour ─────────────────────────────────────────────────────
        SettingsSectionLabel(mobile ? context.l10n.display : 'Behaviour'),
        SettingsCard(
          children: [
            _switchTile(
              icon: Icons.swap_vert_rounded,
              searchId: 'reverseEpisodes',
              title: mobile
                  ? context.l10n.settingsReverseEpisodes
                  : 'Reverse episode list always on',
              subtitle:
                  'Every detail screen opens newest-first; the list button still flips it for that visit',
              value: DetailPrefs.reverseEpisodesDefault,
              onChanged: DetailPrefs.setReverseEpisodesDefault,
              subtitleMaxLines: null,
            ),
            // The TV detail page has no tabs to choose between.
            if (mobile)
              _switchTile(
                icon: Icons.tab_rounded,
                searchId: 'openOnEpisodesTab',
                title: context.l10n.openOnEpisodesTab,
                subtitle: context.l10n.openOnEpisodesTabSubtitle,
                value: DetailPrefs.openOnEpisodes,
                onChanged: DetailPrefs.setOpenOnEpisodes,
                subtitleMaxLines: null,
              ),
          ],
        ),
      ],
    ];
    if (widget.interfaceOptions) return Column(children: options);
    return SettingsScaffold(
      backgroundColor: AppColors.bg,
      title: mobile ? context.l10n.settingsAppearance : 'Theme & colour',
      body: SettingsSearchList(
        padding: const EdgeInsets.only(top: 4, bottom: 32),
        children: options,
      ),
    );
  }

  /// True when the wallpaper is choosing the accent, so a swatch tap can't
  /// apply. Says so rather than doing nothing — the swatches are dimmed, but a
  /// dim control that swallows taps is still confusing.
  bool _blockedByMaterialYou() {
    if (!ThemeController.materialYou) return false;
    // FToast, matching the shell's exit toast — the app doesn't use SnackBars.
    (FToast()..init(context)).showToast(
      gravity: ToastGravity.BOTTOM,
      toastDuration: const Duration(seconds: 2),
      child: Container(
        margin: const EdgeInsets.only(bottom: 40),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xF01C1C1E),
          borderRadius: BorderRadius.circular(24),
        ),
        child: Text(
          context.l10n.turnOffMaterialYouToPickAColourYourself,
          style: TextStyle(color: Colors.white, fontSize: 14),
        ),
      ),
    );
    return true;
  }

  /// Every choice previewed in its OWN face — a list of names all set in the
  /// current font tells you nothing about what you are picking.
  Future<void> _pickFont() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) {
        final scheme = Theme.of(ctx).colorScheme;
        final sheetBg = SettingsPresentation.sheetColor(ctx);
        final accent = SettingsPresentation.accent(ctx, sheetBg);
        final secondary = SettingsPresentation.subtitleColor(ctx);
        return SettingsSheetSurface(
          title: 'App font',
          body: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
            ),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(vertical: 6),
              children: [
                for (final f in AppFontPrefs.fonts)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 2,
                    ),
                    onTap: () => Navigator.pop(ctx, f.family),
                    title: Text(
                      f.label,
                      style: AppText.body.copyWith(
                        fontFamily: f.bundled ? f.family : null,
                        color: f.family == AppFontPrefs.family
                            ? accent
                            : scheme.onSurface,
                        fontWeight: f.family == AppFontPrefs.family
                            ? FontWeight.w600
                            : FontWeight.w400,
                        fontSize: 16,
                      ),
                    ),
                    subtitle: Text(
                      AppFontPrefs.isSystem(f.family)
                          ? "Your phone's default font"
                          : f.bundled
                          ? 'Watch anime, movies and series'
                          : 'Downloads on first use',
                      style: AppText.body.copyWith(
                        fontFamily: f.bundled ? f.family : null,
                        color: secondary,
                        fontSize: 13,
                      ),
                    ),
                    trailing: f.family == AppFontPrefs.family
                        ? Icon(Icons.check_rounded, color: accent)
                        : (f.bundled || AppFontPrefs.isSystem(f.family)
                              ? null
                              : Icon(
                                  Icons.download_outlined,
                                  size: 18,
                                  color: SettingsPresentation.chevronColor(ctx),
                                )),
                  ),
              ],
            ),
          ),
        );
      },
    );
    if (picked == null || !mounted || picked == AppFontPrefs.family) return;
    // Fetch BEFORE saving. Saving first would restart the app into a family
    // Flutter has never loaded, which draws the platform default and reads as
    // the setting having been ignored.
    if (!AppFontPrefs.isBundled(picked)) {
      final ok = await AppFontPrefs.ensure(picked);
      if (!mounted) return;
      if (!ok) {
        showAppToast(context, "Couldn't download that font — still online?");
        return;
      }
    }
    await AppFontPrefs.setFamily(picked);
    if (mounted) setState(() {});
  }

  /// Section description under a [SettingsSectionLabel], indented to match it.
  Widget _blurb(String text) => Builder(
    builder: (context) => Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        useMobileSettings ? 20 : 28,
        0,
        useMobileSettings ? 20 : 22,
        10,
      ),
      child: Text(
        text,
        style: AppText.body.copyWith(
          fontSize: 13,
          color: useMobileSettings
              ? SettingsPresentation.subtitleColor(context)
              : AppColors.textTertiary,
        ),
      ),
    ),
  );

  /// A [SettingsTile] with a switch. The whole row toggles, which is how the
  /// rest of Settings behaves — the switch alone was a small target.
  Widget _switchTile({
    required IconData icon,
    String? searchId,
    required String title,
    String? subtitle,
    required bool value,
    required Future<void> Function(bool) onChanged,
    int? subtitleMaxLines = 1,
  }) {
    Future<void> flip(bool v) async {
      await onChanged(v);
      if (mounted) setState(() {});
    }

    return SettingsTile(
      icon: icon,
      title: title,
      searchId: searchId,
      subtitle: subtitle,
      subtitleMaxLines: subtitleMaxLines,
      onTap: () => flip(!value),
      trailing: Switch.adaptive(
        value: value,
        activeThumbColor: useMobileSettings ? null : AppColors.accent,
        onChanged: flip,
      ),
    );
  }

  static List<(ListAnimStyle, String, String)> _animStyles(
    BuildContext context,
  ) => [
    (ListAnimStyle.rise, context.l10n.animRise, context.l10n.animRiseDesc),
    (ListAnimStyle.fade, context.l10n.animFade, context.l10n.animFadeDesc),
    (ListAnimStyle.zoom, context.l10n.animZoom, context.l10n.animZoomDesc),
  ];

  (ListAnimStyle, String, String) _animStyle(BuildContext context) =>
      _animStyles(context).firstWhere(
        (o) => o.$1 == AnimationPrefs.style,
        orElse: () => _animStyles(context).first,
      );
  String _animStyleName(BuildContext context) => _animStyle(context).$2;
  String _animStyleBlurb(BuildContext context) => _animStyle(context).$3;

  static String _barModeName(BarMode m) => switch (m) {
    BarMode.floating => 'Floating',
    BarMode.pinned => 'Pinned',
    BarMode.sticky => 'Sticky',
  };

  static String _barModeBlurb(BarMode m) => switch (m) {
    BarMode.floating => 'Hides as you scroll down, returns as you scroll up',
    BarMode.pinned => 'Always stays at the top',
    BarMode.sticky => 'Scrolls away, comes back only at the very top',
  };

  Future<void> _pickBarMode() async {
    final picked = await showSettingsOptionSheet<BarMode>(
      context,
      title: 'App bar',
      options: [
        for (final m in BarMode.values)
          SettingsSheetOption(
            value: m,
            title: _barModeName(m),
            subtitle: _barModeBlurb(m),
          ),
      ],
      current: GlassPrefs.barMode,
    );
    if (picked == null) return;
    await GlassPrefs.setBarMode(picked);
    if (mounted) setState(() {});
  }

  Future<void> _pickListRemovalAnimation() async {
    final picked = await showSettingsOptionSheet<bool>(
      context,
      title: context.l10n.listRemovalAnimation,
      options: [
        SettingsSheetOption(value: false, title: context.l10n.animDisintegrate),
        SettingsSheetOption(value: true, title: context.l10n.animFade),
      ],
      current: AnimationPrefs.fadeListRemovals,
    );
    if (picked == null) return;
    await AnimationPrefs.setFadeListRemovals(picked);
    if (mounted) setState(() {});
  }

  /// Style picker. Was three rows always on the page; a sheet keeps the screen
  /// short and matches how the other settings pickers behave.
  Future<void> _pickAnimStyle() async {
    final picked = await showSettingsOptionSheet<ListAnimStyle>(
      context,
      title: context.l10n.animationStyle,
      options: [
        for (final (style, name, blurb) in _animStyles(context))
          SettingsSheetOption(value: style, title: name, subtitle: blurb),
      ],
      current: AnimationPrefs.style,
    );
    if (picked == null) return;
    await AnimationPrefs.setStyle(picked);
    if (mounted) setState(() {});
  }
}

/// A single accent option, rendered as a mini app preview in that colour.
class _AccentCard extends StatelessWidget {
  const _AccentCard({
    required this.name,
    required this.color,
    required this.selected,
    required this.isDefault,
    required this.onTap,
  });

  final String name;
  final Color color;
  final bool selected;
  final bool isDefault;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final mobile = SettingsPresentation.useMobile(context);
    final scheme = Theme.of(context).colorScheme;
    final cardBg = mobile
        ? SettingsPresentation.cardColor(context)
        : AppColors.surface;
    final border = mobile
        ? SettingsPresentation.borderColor(context)
        : AppColors.hairline;
    final selectedBorder = mobile
        ? SettingsPresentation.accent(context, cardBg)
        : color;
    final titleColor = mobile ? scheme.onSurface : AppColors.textPrimary;
    final mutedColor = mobile
        ? SettingsPresentation.subtitleColor(context)
        : AppColors.textSecondary;

    return tvTapTarget(
      GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 98,
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? selectedBorder : border,
                width: selected ? 2 : 1,
              ),
            ),
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(height: 58, child: _preview(context, color, selected)),
                const SizedBox(height: 8),
                Text(
                  isDefault ? context.l10n.defaultLabel : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: selected ? titleColor : mutedColor,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      label: isDefault ? context.l10n.defaultLabel : name,
    );
  }
}

/// The "Custom" option — opens a colour wheel. Preview shows a rainbow sweep,
/// or the current custom colour when one is active.
class _CustomCard extends StatelessWidget {
  const _CustomCard({
    required this.selected,
    required this.currentColor,
    required this.onTap,
  });
  final bool selected;
  final Color currentColor;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final mobile = SettingsPresentation.useMobile(context);
    final scheme = Theme.of(context).colorScheme;
    final cardBg = mobile
        ? SettingsPresentation.cardColor(context)
        : AppColors.surface;
    final border = mobile
        ? SettingsPresentation.borderColor(context)
        : AppColors.hairline;
    final titleColor = mobile ? scheme.onSurface : AppColors.textPrimary;
    final mutedColor = mobile
        ? SettingsPresentation.subtitleColor(context)
        : AppColors.textSecondary;

    return tvTapTarget(
      GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: SizedBox(
          width: 98,
          child: Container(
            decoration: BoxDecoration(
              color: cardBg,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: selected ? currentColor : border,
                width: selected ? 2 : 1,
              ),
            ),
            padding: const EdgeInsets.all(8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  height: 58,
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(10),
                      gradient: const SweepGradient(
                        colors: [
                          Color(0xFFFF4D57),
                          Color(0xFFFFB020),
                          Color(0xFF32D583),
                          Color(0xFF3DD6D0),
                          Color(0xFF4D8DFF),
                          Color(0xFF9B6DFF),
                          Color(0xFFFF5FA2),
                          Color(0xFFFF4D57),
                        ],
                      ),
                    ),
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.all(7),
                        decoration: BoxDecoration(
                          color: cardBg,
                          shape: BoxShape.circle,
                        ),
                        child: Icon(
                          selected
                              ? Icons.check_rounded
                              : Icons.colorize_rounded,
                          color: titleColor,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  context.l10n.custom,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.caption.copyWith(
                    color: selected ? titleColor : mutedColor,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
      label: context.l10n.custom,
    );
  }
}

Widget _preview(BuildContext context, Color color, bool selected) {
  final mobile = SettingsPresentation.useMobile(context);
  final scheme = Theme.of(context).colorScheme;
  final innerBg = mobile
      ? scheme.onSurface.withValues(alpha: 0.07)
      : AppColors.surface2;
  final barMuted = mobile
      ? scheme.onSurface.withValues(alpha: 0.28)
      : AppColors.textTertiary;

  return Stack(
    children: [
      Container(
        width: double.infinity,
        height: double.infinity,
        decoration: BoxDecoration(
          color: innerBg,
          borderRadius: BorderRadius.circular(10),
        ),
        padding: const EdgeInsets.all(9),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            Container(
              height: 5,
              width: 34,
              decoration: BoxDecoration(
                color: barMuted,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
            Row(
              children: [
                Container(
                  width: 40,
                  height: 13,
                  decoration: BoxDecoration(
                    color: color,
                    borderRadius: BorderRadius.circular(7),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  width: 13,
                  height: 13,
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.22),
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ),
            Container(
              height: 4,
              width: 58,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ],
        ),
      ),
      if (selected)
        Positioned(
          top: 3,
          right: 3,
          child: Container(
            padding: const EdgeInsets.all(2),
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: Border.all(
                color: mobile
                    ? SettingsPresentation.cardColor(context)
                    : AppColors.surface2,
                width: 2,
              ),
            ),
            child: Icon(
              Icons.check_rounded,
              color: color.computeLuminance() > 0.45
                  ? Colors.black
                  : Colors.white,
              size: 11,
            ),
          ),
        ),
    ],
  );
}
