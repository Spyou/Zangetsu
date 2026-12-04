import 'package:flutter/material.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/tv/tv_focusable.dart';

/// Compact glass pill used across the TV search pages (search controls,
/// filter chips, the Sources and Filters & Genres pages).
///
/// Resting: a faint white glass fill with a hairline border. Focused: solid
/// white with black text and icon. [selected] gives the picked look (a
/// brighter grey-white tint, never red). Text and icons sit dead centre.
class TvGlassPill extends StatelessWidget {
  /// Builds one pill; [onTap] runs on OK (released) or a tap.
  const TvGlassPill({
    super.key,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.icon,
    this.trailingIcon,
    this.leading,
    this.badge,
    this.selected = false,
    this.autofocus = false,
    this.focusNode,
    this.height = 34,
    this.fontSize = 14,
    this.horizontalPadding = 13,
    this.semanticLabel,
  });

  /// Text on the pill.
  final String label;

  /// Called when the pill is activated.
  final VoidCallback onTap;

  /// Optional held-OK (or touch long-press) action, for example flipping a
  /// sort direction. Null keeps OK a plain press.
  final VoidCallback? onLongPress;

  /// Optional icon before the label.
  final IconData? icon;

  /// Optional icon after the label (for example a remove cross or a chevron).
  final IconData? trailingIcon;

  /// Optional widget before the label, drawn instead of [icon] (for example
  /// the small source badge on the Sources pill).
  final Widget? leading;

  /// Optional count shown in a small round badge after the label; hidden
  /// when null or zero.
  final int? badge;

  /// Picked state: a brighter tint so it reads as on.
  final bool selected;

  /// Whether this pill takes focus when the page opens.
  final bool autofocus;

  /// Optional external focus node.
  final FocusNode? focusNode;

  /// Pill height in logical pixels.
  final double height;

  /// Label size in logical pixels.
  final double fontSize;

  /// Space left and right of the content.
  final double horizontalPadding;

  /// Accessible name; defaults to [label].
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final radius = height / 2;
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      waitForKeyUp: true,
      requireKeyDown: true,
      scale: 1.05,
      variant: TvFocusVariant.none,
      borderRadius: radius,
      semanticLabel: semanticLabel ?? label,
      onTap: onTap,
      onLongPress: onLongPress,
      builder: (focused) {
        final fg = focused ? Colors.black : AppColors.textPrimary;
        final iconColor = focused
            ? Colors.black
            : (selected ? Colors.white : AppColors.textSecondary);
        return Container(
          height: height,
          padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
          decoration: BoxDecoration(
            color: focused
                ? Colors.white
                : Colors.white.withValues(alpha: selected ? 0.20 : 0.09),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(
              color: focused
                  ? Colors.white
                  : Colors.white.withValues(alpha: selected ? 0.18 : 0.07),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (leading != null) ...[
                leading!,
                SizedBox(width: horizontalPadding * 0.55),
              ] else if (icon != null) ...[
                Icon(icon, size: fontSize + 1, color: iconColor),
                const SizedBox(width: 7),
              ],
              Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  color: fg,
                  fontSize: fontSize,
                  height: 1,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (badge != null && badge! > 0) ...[
                const SizedBox(width: 7),
                _CountBadge(count: badge!, inverted: focused),
              ],
              if (trailingIcon != null) ...[
                const SizedBox(width: 6),
                Icon(trailingIcon, size: fontSize + 1, color: iconColor),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// Small round count shown on a pill (for example active filters).
class _CountBadge extends StatelessWidget {
  /// [inverted] swaps to a black badge on the focused white pill.
  const _CountBadge({required this.count, required this.inverted});

  /// Number shown.
  final int count;

  /// True while the pill is focused.
  final bool inverted;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 18),
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: inverted ? Colors.black : AppColors.accent,
        borderRadius: BorderRadius.circular(9),
      ),
      child: Text(
        '$count',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 11,
          height: 1,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
