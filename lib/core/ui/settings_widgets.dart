import 'floating_glass_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import '../app_mode.dart';
import '../di/injector.dart';
import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../tv/tv_back_button.dart';
import '../tv/tv_list_focusable.dart';
import '../tv/tv_settings_panel.dart';
import 'settings_search_target.dart';

/// Opts a Settings subtree into the mobile surfaces and control theme.
class SettingsPresentation extends InheritedWidget {
  const SettingsPresentation({super.key, required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsPresentation>() !=
      null;

  static bool useMobile(BuildContext context) => of(context) || !_isTvDevice();

  static bool isLight(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light;

  static Color accent(BuildContext context, Color surface) {
    final foreground = Theme.of(context).colorScheme.onSurface;
    var color = AppColors.accent;
    final backgroundLuminance = surface.computeLuminance() + .05;
    for (var step = 0; step < 10; step++) {
      final luminance = color.computeLuminance() + .05;
      final contrast = luminance > backgroundLuminance
          ? luminance / backgroundLuminance
          : backgroundLuminance / luminance;
      if (contrast >= 4.5) return color;
      color = Color.lerp(AppColors.accent, foreground, (step + 1) / 10)!;
    }
    return foreground;
  }

  /// Elevated grouped card surface, clearly separated on Pure Black AMOLED,
  /// Dark, Material You, Custom Background, and Light themes.
  static Color cardColor(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = theme.scaffoldBackgroundColor;
    if (scheme.brightness == Brightness.light) {
      if (bg.computeLuminance() <= 0.92) return Colors.white;
      final low = scheme.surfaceContainerLow;
      if (low.toARGB32() != bg.toARGB32()) return low;
      return Color.alphaBlend(scheme.onSurface.withValues(alpha: 0.04), bg);
    }
    if (bg.computeLuminance() < 0.002 ||
        bg.toARGB32() == AppColors.defaultBg.toARGB32()) {
      return const Color(0xFF131319);
    }
    return Color.alphaBlend(scheme.onSurface.withValues(alpha: 0.06), bg);
  }

  /// Modal bottom-sheet surface harmonised with [cardColor].
  static Color sheetColor(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = theme.scaffoldBackgroundColor;
    if (scheme.brightness == Brightness.light) {
      return scheme.surfaceContainerLowest;
    }
    if (bg.computeLuminance() < 0.002 ||
        bg.toARGB32() == AppColors.defaultBg.toARGB32()) {
      return const Color(0xFF15151C);
    }
    return Color.alphaBlend(scheme.onSurface.withValues(alpha: 0.08), bg);
  }

  static Color borderColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.07);

  static Color dividerColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.07);

  static Color iconBadgeFill(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08);

  static Color iconBadgeForeground(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.86);

  /// The round, theme-coloured spot behind a row's icon.
  static BoxDecoration badge(BuildContext context, {Color? color}) =>
      BoxDecoration(
        color: (color ?? accent(context, cardColor(context))).withValues(
          alpha: 0.18,
        ),
        shape: BoxShape.circle,
      );

  static Color subtitleColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.58);

  static Color chevronColor(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45);

  @override
  bool updateShouldNotify(SettingsPresentation oldWidget) => false;
}

/// Compact, flat app bar for pushed settings screens — an 18px title with a
/// bottom hairline, matching the in-tab section header so drilling deeper keeps
/// the same header. Inherits the transparent/flat [AppBarTheme].
/// Set [showBack] false when the screen is a nav-shell TAB rather than a pushed
/// page — there's nothing to pop back to, and the implicit arrow would be dead.
PreferredSizeWidget settingsAppBar(
  String title, {
  List<Widget>? actions,
  Widget? titleContent,
  bool showBack = true,
  VoidCallback? onBack,
}) {
  final tvBack = showBack && _isTvDevice();
  // Phones get the glass header (jelly back + actions); TV keeps the plain bar.
  return floatingGlassPageAppBar(
    AppBar(
      // TV settings lists don't clip (the focus outline paints outside a row),
      // so rows scrolled up would show through a clear bar. Paint it solid.
      backgroundColor: _isTvDevice() ? AppColors.bg : null,
      surfaceTintColor: _isTvDevice() ? Colors.transparent : null,
      titleSpacing: tvBack ? 8 : (showBack ? 4 : 16),
      automaticallyImplyLeading: showBack && !tvBack && onBack == null,
      toolbarHeight: tvBack ? 72 : kToolbarHeight,
      title: tvBack
          ? Row(
              children: [
                TvBackButton(onPressed: onBack),
                const SizedBox(width: 12),
                Expanded(
                  child:
                      titleContent ??
                      Text(
                        title,
                        style: AppText.barTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                ),
              ],
            )
          : titleContent ?? Text(title, style: AppText.barTitle),
      actions: actions,
      leading: showBack && !tvBack && onBack != null
          ? IconButton(
              tooltip: 'Back',
              onPressed: onBack,
              icon: const Icon(Icons.arrow_back),
            )
          : null,
      bottom: const PreferredSize(
        preferredSize: Size.fromHeight(1),
        child: Divider(height: 1, thickness: 1, color: AppColors.hairline),
      ),
    ),
  );
}

bool _isTvDevice() => sl.isRegistered<AppMode>() && sl<AppMode>().isTv;

/// One settings list row inside a [SettingsCard]: a rounded tinted icon tile +
/// title with an optional description under it + trailing chevron / switch /
/// value. Set [destructive] for the danger tint, or [iconAccent] to tint the
/// icon tile with the accent (used for a card's lead row).
///
/// On TV, tappable rows are wrapped in [TvListFocusable] (white pill) so D-pad
/// focus sits on top of the opaque card — bare [InkWell] focus is invisible.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.semanticLabel,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.subtitleMaxLines = 1,
    this.iconAccent = false,
    this.iconHeroTag,
    this.autofocus = false,
    this.leading,
    this.searchId,
    this.valueText,
    this.subtitleIsValue = false,
    this.tvHelp,
  });

  final IconData icon;
  final String title;
  final String? subtitle;

  /// Optional TV focus announcement that includes the row’s status.
  final String? semanticLabel;

  /// Max description lines before ellipsis. Default 1 (compact tile); pass null
  /// to let a long description wrap fully (used by toggle rows).
  final int? subtitleMaxLines;

  /// Rendered on the right. When null and [onTap] is set, a chevron is
  /// drawn instead.
  final Widget? trailing;
  final VoidCallback? onTap;

  /// Renders the icon + title in the coral danger tint.
  final bool destructive;

  /// Accent-tint the icon tile (a card's lead row).
  final bool iconAccent;

  /// Optional Hero source for the leading icon.
  final Object? iconHeroTag;

  /// TV only: land D-pad focus here first (typically the first row on a page).
  final bool autofocus;

  /// Custom leading widget. When null, the standard [icon] box is drawn.
  final Widget? leading;
  final String? searchId;
  final String? valueText;

  /// TV settings panel only: [subtitle] is the current value, so it goes at
  /// the end of the row, and [tvHelp] says what the setting does.
  final bool subtitleIsValue;
  final String? tvHelp;

  /// Every on/off control looks the same in the panel, also when the page
  /// wrapped it in something.
  static Widget _panelControl(Widget control, {required bool enabled}) =>
      switch (control) {
        Switch() => TvSettingsSwitch(value: control.value, enabled: enabled),
        Checkbox() => TvSettingsSwitch(
          value: control.value ?? false,
          enabled: enabled,
        ),
        ExcludeFocus() => _panelControl(control.child, enabled: enabled),
        ValueListenableBuilder<bool>() => ValueListenableBuilder<bool>(
          valueListenable: control.valueListenable,
          child: control.child,
          builder: (context, value, child) => _panelControl(
            control.builder(context, value, child),
            enabled: enabled,
          ),
        ),
        _ => enabled ? ExcludeFocus(child: control) : control,
      };

  /// The row drawn for the TV settings panel.
  Widget _panelRow(FocusNode? focusNode) {
    final control = trailing;
    // OK works the whole row, also where only the switch reacts on a phone.
    final VoidCallback? tap;
    if (onTap != null) {
      tap = onTap;
    } else if (control is Switch && control.onChanged != null) {
      tap = () => control.onChanged!(!control.value);
    } else {
      tap = null;
    }
    // A row that never gets focus has no help line to show its text in.
    final value = subtitleIsValue || (tap == null && control == null)
        ? subtitle
        : null;
    return TvSettingsRow(
      title: title,
      icon: icon,
      leading: leading == null
          ? null
          : SizedBox.square(dimension: 28, child: FittedBox(child: leading)),
      help: subtitleIsValue ? tvHelp : (tvHelp ?? subtitle),
      autofocus: autofocus,
      focusNode: focusNode,
      semanticLabel:
          semanticLabel ?? (value == null ? title : '$title, $value'),
      destructive: destructive,
      onTap: tap,
      trailing: control != null
          ? _panelControl(control, enabled: tap != null)
          : value != null
          ? TvSettingsValue(value, chevron: tap != null)
          : tap == null
          ? null
          : const TvSettingsValue(''),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = _isTvDevice();
    final tap = onTap;
    if (isTv && TvSettingsPanel.maybeOf(context) != null) {
      return SettingsSearchTarget.reveal(
        context,
        title,
        _panelRow,
        id: searchId,
        focus: true,
      );
    }

    return SettingsSearchTarget.reveal(
      context,
      title,
      (focusNode) {
        if (isTv && tap != null) {
          return TvListFocusable(
            autofocus: autofocus,
            focusNode: focusNode,
            semanticLabel: semanticLabel ?? title,
            onTap: tap,
            child: ExcludeSemantics(
              child: _row(context, onTap: null, wrapTrailing: true),
            ),
          );
        }
        return _row(context, onTap: tap, wrapTrailing: false);
      },
      id: searchId,
      focus: isTv && tap != null,
    );
  }

  Widget _row(
    BuildContext context, {
    required VoidCallback? onTap,
    required bool wrapTrailing,
  }) {
    final mobile = SettingsPresentation.useMobile(context);
    final scheme = Theme.of(context).colorScheme;
    final cardSurface = mobile
        ? SettingsPresentation.cardColor(context)
        : AppColors.settingsCard;
    final accent = mobile
        ? SettingsPresentation.accent(context, cardSurface)
        : AppColors.accent;
    final primary = mobile ? scheme.onSurface : AppColors.textPrimary;
    final secondary = mobile
        ? SettingsPresentation.subtitleColor(context)
        : AppColors.textSecondary;
    final chevronColor = mobile
        ? SettingsPresentation.chevronColor(context)
        : AppColors.textTertiary;
    final fg = destructive ? (mobile ? scheme.error : accent) : null;
    final accented = destructive || iconAccent;
    final accentTint = destructive && mobile ? scheme.error : accent;

    Widget? trailingWidget;
    if (trailing != null) {
      // Switches / custom trailings must not steal D-pad traversal on TV.
      trailingWidget = wrapTrailing ? ExcludeFocus(child: trailing!) : trailing;
    } else if (this.onTap != null) {
      trailingWidget = Icon(
        Directionality.of(context) == TextDirection.rtl && mobile
            ? Icons.chevron_left_rounded
            : Icons.chevron_right_rounded,
        color: chevronColor,
        size: 20,
      );
    }

    Widget leading =
        this.leading ??
        Container(
          width: mobile ? 40 : 34,
          height: mobile ? 40 : 34,
          alignment: Alignment.center,
          decoration: mobile
              ? SettingsPresentation.badge(context, color: accentTint)
              : BoxDecoration(
                  color: accented
                      ? accentTint.withValues(alpha: 0.14)
                      : Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
          child: Icon(
            icon,
            color: accented || mobile ? accentTint : secondary,
            size: mobile ? 21 : 19,
          ),
        );
    if (iconHeroTag != null) {
      leading = Hero(tag: iconHeroTag!, child: leading);
    }
    final piece = SettingsPiece._of(context);
    if (piece != null && onTap != null) {
      leading = ScaleTransition(scale: piece.iconScale, child: leading);
    }

    final body = Padding(
      padding: EdgeInsets.symmetric(horizontal: mobile ? 14 : 15, vertical: 12),
      child: Row(
        children: [
          leading,
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: AppText.headline.copyWith(
                    color: fg ?? primary,
                    fontWeight: FontWeight.w600,
                    fontSize: 15.5,
                  ),
                  maxLines: mobile ? 2 : 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    subtitle!,
                    style: (mobile ? AppText.body : AppText.caption).copyWith(
                      color: secondary,
                      fontSize: mobile ? 13 : 12.8,
                      fontWeight: mobile ? FontWeight.w400 : FontWeight.w500,
                      height: 1.3,
                    ),
                    maxLines: subtitleMaxLines,
                    overflow: subtitleMaxLines == null
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                  ),
                ],
                if (mobile && valueText != null) ...[
                  const SizedBox(height: 3),
                  Text(
                    valueText!,
                    style: AppText.body.copyWith(
                      color: secondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (trailingWidget != null) ...[
            const SizedBox(width: 12),
            trailingWidget,
          ],
        ],
      ),
    );

    if (onTap == null) return body;

    return InkWell(
      onTap: onTap,
      onHighlightChanged: piece?.press,
      splashColor: accent.withValues(alpha: 0.12),
      highlightColor: accent.withValues(alpha: 0.10),
      child: body,
    );
  }
}

/// Groups its rows into one rounded block: on phones each row is its own piece
/// with a small gap, on TV one card with hairline dividers. Category separation
/// comes from the [SettingsSectionLabel] above it.
///
/// On TV, [clipBehavior] is [Clip.none] so [TvListFocusable] / [TvFocusable]
/// focus chrome is not cropped at the card edges (phone keeps antiAlias so
/// Material ripples stay rounded).
class SettingsCard extends StatelessWidget {
  const SettingsCard({
    super.key,
    required this.children,
    this.margin,
    this.radius = 16,
  });

  final List<Widget> children;
  final EdgeInsetsGeometry? margin;
  final double radius;

  /// Subtle internal row divider aligned with row text start.
  static Widget rowDivider(
    BuildContext context, {
    double? startIndent,
    double? endIndent,
  }) {
    final mobile = SettingsPresentation.useMobile(context);
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: startIndent ?? (mobile ? 70 : 63),
        end: endIndent ?? (mobile ? 16 : 0),
      ),
      child: Divider(
        height: 1,
        thickness: 1,
        color: mobile
            ? SettingsPresentation.dividerColor(context)
            : AppColors.hairline,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = _isTvDevice();
    if (SettingsPresentation.useMobile(context)) return _pieces(context);
    if (isTv && TvSettingsPanel.maybeOf(context) != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) rows.add(rowDivider(context));
      rows.add(children[i]);
    }
    return Padding(
      padding:
          margin ??
          (isTv
              ? const EdgeInsets.fromLTRB(28, 0, 20, 0)
              : const EdgeInsets.fromLTRB(16, 0, 16, 0)),
      child: Material(
        color: AppColors.settingsCard,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
        ),
        // Paint row ink on this surface and leave TV focus outlines unclipped.
        clipBehavior: isTv ? Clip.none : Clip.antiAlias,
        child: Padding(
          padding: isTv
              ? const EdgeInsets.symmetric(vertical: 4)
              : EdgeInsets.zero,
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ),
    );
  }

  Widget _pieces(BuildContext context) {
    return Padding(
      padding: margin ?? const EdgeInsets.symmetric(horizontal: 16),
      // The block's own corners come from here, so they stay round even when
      // the first or last row hides itself.
      child: ClipRRect(
        borderRadius: BorderRadius.circular(26),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final (i, child) in children.indexed)
              Padding(
                key: child.key == null ? null : ValueKey(child.key),
                padding: EdgeInsets.only(top: i == 0 ? 0 : 3),
                child: SettingsPiece(
                  child: Center(heightFactor: 1, child: child),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One row's own card on phones. Pressing a [SettingsTile] in it rounds the
/// corners and pops the icon, then both spring back.
class SettingsPiece extends StatefulWidget {
  const SettingsPiece({super.key, required this.child});

  final Widget child;

  static _SettingsPieceState? _of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_PieceScope>()?.piece;

  @override
  State<SettingsPiece> createState() => _SettingsPieceState();
}

class _SettingsPieceState extends State<SettingsPiece>
    with SingleTickerProviderStateMixin {
  static final _spring = SpringDescription.withDampingRatio(
    mass: 1,
    stiffness: 600,
    ratio: 0.55,
  );

  /// 0 at rest, 1 pressed; goes a little past both on the way.
  late final _pressed = AnimationController.unbounded(vsync: this, value: 0)
    ..addListener(_release);
  late final Animation<double> iconScale = _pressed.drive(
    Tween(begin: 1, end: 1.12),
  );
  bool _down = false;
  double _target = 0;

  void press(bool down) {
    _down = down;
    if (MediaQuery.disableAnimationsOf(context)) return;
    if (down) {
      _springTo(1);
    } else {
      _release();
    }
  }

  /// A quick tap is over before anything moved, so it still gets to the top
  /// first.
  void _release() {
    if (!_down && _target == 1 && _pressed.value >= 0.9) _springTo(0);
  }

  void _springTo(double target) {
    _target = target;
    _pressed.animateWith(
      SpringSimulation(_spring, _pressed.value, target, _pressed.velocity),
    );
  }

  @override
  void dispose() {
    _pressed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _pressed,
    builder: (context, child) => Material(
      color: SettingsPresentation.cardColor(context),
      borderRadius: BorderRadius.circular(
        (8 + 22 * _pressed.value).clamp(0, 40),
      ),
      animationDuration: Duration.zero,
      clipBehavior: Clip.antiAlias,
      child: child,
    ),
    child: _PieceScope(piece: this, child: widget.child),
  );
}

/// The inside of a [SettingsPiece] laid out by hand, with the same press as a
/// [SettingsTile]: the corners round and [leading] pops.
class SettingsPieceRow extends StatelessWidget {
  const SettingsPieceRow({
    super.key,
    this.leading,
    required this.child,
    this.trailing,
    this.padding = const EdgeInsetsDirectional.fromSTEB(14, 12, 4, 12),
    this.onTap,
    this.onLongPress,
    this.bottom,
  });

  final Widget? leading;
  final Widget child;
  final Widget? trailing;

  /// Under the row, across its full width.
  final Widget? bottom;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final piece = SettingsPiece._of(context);
    final accent = SettingsPresentation.accent(
      context,
      SettingsPresentation.cardColor(context),
    );
    final row = Row(
      children: [
        if (leading != null) ...[
          if (piece == null)
            leading!
          else
            ScaleTransition(scale: piece.iconScale, child: leading),
          const SizedBox(width: 14),
        ],
        Expanded(child: child),
        ?trailing,
      ],
    );
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      onHighlightChanged: piece?.press,
      splashColor: accent.withValues(alpha: 0.12),
      highlightColor: accent.withValues(alpha: 0.10),
      child: Padding(
        padding: padding,
        child: Column(mainAxisSize: MainAxisSize.min, children: [row, ?bottom]),
      ),
    );
  }
}

class _PieceScope extends InheritedWidget {
  const _PieceScope({required this.piece, required super.child});

  final _SettingsPieceState piece;

  @override
  bool updateShouldNotify(_PieceScope oldWidget) => false;
}

/// Section category header: on mobile, a leading vertical accent pill beside a
/// SemiBold title; on TV, a compact uppercase accent label.
class SettingsSectionLabel extends StatelessWidget {
  const SettingsSectionLabel(
    this.label, {
    super.key,
    this.first = false,
    this.muted = false,
    this.searchId,
  });
  final String label;

  /// The topmost section: tighter top padding.
  final bool first;

  /// Render in a quiet grey instead of the accent on TV — for showcase screens
  /// where accent-on-everything reads busy.
  final bool muted;
  final String? searchId;

  @override
  Widget build(BuildContext context) {
    final mobile = SettingsPresentation.useMobile(context);
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (!mobile) {
      if (TvSettingsPanel.maybeOf(context) != null) {
        return TvSettingsHeading(label, first: first);
      }
      return SettingsSearchTarget.reveal(
        context,
        label,
        (_) => Padding(
          padding: EdgeInsetsDirectional.fromSTEB(28, first ? 4 : 22, 22, 9),
          child: Semantics(
            header: true,
            child: Text(
              label.toUpperCase(),
              style: AppText.overline.copyWith(
                fontSize: 12,
                letterSpacing: 0.6,
                color: muted ? AppColors.textTertiary : AppColors.accent,
              ),
            ),
          ),
        ),
        id: searchId,
      );
    }
    final accent = SettingsPresentation.accent(
      context,
      theme.scaffoldBackgroundColor,
    );
    return SettingsSearchTarget.reveal(
      context,
      label,
      (_) => Padding(
        padding: EdgeInsetsDirectional.fromSTEB(20, first ? 8 : 22, 20, 10),
        child: Semantics(
          header: true,
          child: Row(
            children: [
              Container(
                width: 3.5,
                height: 16,
                decoration: BoxDecoration(
                  color: accent,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: AppText.headline.copyWith(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.1,
                    color: scheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      id: searchId,
    );
  }
}
