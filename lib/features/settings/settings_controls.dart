import 'package:flutter/material.dart';

import '../../core/theme/app_text.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/ui/settings_widgets.dart';

/// Applies the mobile control colors together so related enable, focus, and
/// selected states share a palette across Settings screens and modal sheets.
class SettingsControls extends StatelessWidget {
  const SettingsControls({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = SettingsPresentation.accent(context, scheme.surface);
    final onAccent = accent.computeLuminance() > .179
        ? Colors.black
        : Colors.white;
    final border = BorderSide(color: scheme.onSurface.withValues(alpha: 0.12));

    return Theme(
      data: theme.copyWith(
        sliderTheme: theme.sliderTheme.copyWith(
          activeTrackColor: accent,
          inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.14),
          thumbColor: accent,
          overlayColor: accent.withValues(alpha: 0.16),
          trackHeight: 4.5,
          trackShape: const RoundedRectSliderTrackShape(),
          thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
        ),
        switchTheme: theme.switchTheme.copyWith(
          trackColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            final disabled = states.contains(WidgetState.disabled);
            if (selected) {
              return disabled ? accent.withValues(alpha: 0.38) : accent;
            }
            return scheme.onSurface.withValues(alpha: 0.12);
          }),
          thumbColor: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            final disabled = states.contains(WidgetState.disabled);
            if (selected) {
              return disabled ? onAccent.withValues(alpha: 0.65) : onAccent;
            }
            return scheme.onSurface.withValues(alpha: disabled ? 0.35 : 0.72);
          }),
          trackOutlineColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? Colors.transparent
                : scheme.onSurface.withValues(alpha: 0.18),
          ),
          trackOutlineWidth: const WidgetStatePropertyAll(1.0),
        ),
        segmentedButtonTheme: SegmentedButtonThemeData(
          style: ButtonStyle(
            backgroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? accent.withValues(alpha: 0.16)
                  : Colors.transparent,
            ),
            foregroundColor: WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.selected)
                  ? accent
                  : scheme.onSurface.withValues(alpha: 0.76),
            ),
            side: WidgetStatePropertyAll(border),
            shape: WidgetStatePropertyAll(
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
          ),
        ),
        checkboxTheme: theme.checkboxTheme.copyWith(
          fillColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? accent
                : Colors.transparent,
          ),
          checkColor: WidgetStatePropertyAll(onAccent),
          side: BorderSide(
            color: scheme.onSurface.withValues(alpha: 0.45),
            width: 1.5,
          ),
        ),
        textButtonTheme: TextButtonThemeData(
          style: TextButton.styleFrom(foregroundColor: accent),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: accent,
            foregroundColor: onAccent,
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            foregroundColor: scheme.onSurface,
            side: BorderSide(color: scheme.onSurface.withValues(alpha: 0.14)),
          ),
        ),
      ),
      child: child,
    );
  }
}

class SettingsSlider extends StatelessWidget {
  const SettingsSlider({
    super.key,
    required this.title,
    required this.value,
    required this.min,
    required this.max,
    required this.format,
    required this.onChanged,
    this.description,
    this.step,
    this.trackDirection,
    this.divisions,
    this.onChangeEnd,
  });

  final String title;
  final String? description;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final double? step;
  final TextDirection? trackDirection;
  final String Function(double) format;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final cardSurface = SettingsPresentation.cardColor(context);
    final accent = SettingsPresentation.accent(context, cardSurface);
    final secondary = SettingsPresentation.subtitleColor(context);
    final enabled = onChanged != null;

    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.headline.copyWith(
                    color: enabled ? scheme.onSurface : secondary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                format(value),
                style: AppText.caption.copyWith(
                  color: enabled ? accent : secondary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (description case final text?) ...[
            const SizedBox(height: 4),
            Text(
              text,
              style: AppText.body.copyWith(
                color: secondary,
                fontSize: 13,
                fontWeight: FontWeight.w400,
                height: 1.3,
              ),
            ),
          ],
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: accent,
              inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.14),
              thumbColor: accent,
              overlayColor: accent.withValues(alpha: 0.16),
              trackHeight: 4.5,
              trackShape: const RoundedRectSliderTrackShape(),
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7.5),
            ),
            child: Directionality(
              textDirection: trackDirection ?? Directionality.of(context),
              child: Slider(
                value: value,
                min: min,
                max: max,
                divisions: divisions,
                label: format(value),
                semanticFormatterCallback: format,
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class SettingsStatusBadge extends StatelessWidget {
  const SettingsStatusBadge({super.key, required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final surface = SettingsPresentation.cardColor(context);
    final accent = SettingsPresentation.accent(context, surface);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.sizeOf(context).width * .28,
          ),
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppText.caption.copyWith(
              color: accent,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsSheetOption<T> {
  const SettingsSheetOption({
    required this.value,
    required this.title,
    this.subtitle,
  });

  final T value;
  final String title;
  final String? subtitle;
}

/// Shared modal bottom-sheet shell matching Settings card surfaces & dividers.
class SettingsSheetSurface extends StatelessWidget {
  const SettingsSheetSurface({
    super.key,
    required this.title,
    this.subtitle,
    required this.body,
  });

  final String title;
  final String? subtitle;
  final Widget body;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sheetBg = SettingsPresentation.sheetColor(context);
    final secondary = SettingsPresentation.subtitleColor(context);
    const topRadius = BorderRadius.vertical(top: Radius.circular(24));

    return SettingsPresentation(
      child: SettingsControls(
        child: Material(
          color: sheetBg,
          shape: RoundedRectangleBorder(
            borderRadius: topRadius,
            side: BorderSide(color: SettingsPresentation.borderColor(context)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  margin: const EdgeInsets.only(top: 12, bottom: 8),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.onSurface.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    4,
                    20,
                    subtitle == null ? 10 : 4,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      title,
                      style: AppText.headline.copyWith(
                        color: scheme.onSurface,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(
                        subtitle!,
                        style: AppText.body.copyWith(
                          color: secondary,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ),
                Divider(
                  color: SettingsPresentation.dividerColor(context),
                  height: 1,
                  thickness: 1,
                ),
                Flexible(child: body),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Presents a themed option picker bottom sheet on mobile Settings screens.
Future<T?> showSettingsOptionSheet<T>(
  BuildContext context, {
  required String title,
  String? subtitle,
  required List<SettingsSheetOption<T>> options,
  required T current,
  double maxHeightFraction = 0.65,
}) {
  if (TvSettingsPanel.maybeOf(context) != null) {
    return pickInTvPanel<T>(
      Navigator.of(context),
      title: title,
      help: subtitle,
      options: [for (final o in options) (o.value, o.title)],
      optionHelp: {
        for (final o in options)
          if (o.subtitle != null) o.value: o.subtitle!,
      },
      current: current,
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      final sheetBg = SettingsPresentation.sheetColor(ctx);
      final accent = SettingsPresentation.accent(ctx, sheetBg);
      final secondary = SettingsPresentation.subtitleColor(ctx);

      return SettingsSheetSurface(
        title: title,
        subtitle: subtitle,
        body: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * maxHeightFraction,
          ),
          child: ListView.separated(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(vertical: 6),
            itemCount: options.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              thickness: 1,
              indent: 20,
              endIndent: 20,
              color: SettingsPresentation.dividerColor(ctx),
            ),
            itemBuilder: (_, index) {
              final option = options[index];
              final selected = option.value == current;
              return ListTile(
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 20,
                  vertical: 2,
                ),
                title: Text(
                  option.title,
                  style: AppText.body.copyWith(
                    color: selected ? accent : scheme.onSurface,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    fontSize: 15.5,
                  ),
                ),
                subtitle: option.subtitle == null
                    ? null
                    : Text(
                        option.subtitle!,
                        style: AppText.body.copyWith(
                          color: secondary,
                          fontSize: 13,
                        ),
                      ),
                trailing: selected
                    ? Icon(Icons.check_rounded, color: accent, size: 20)
                    : null,
                onTap: () => Navigator.pop(ctx, option.value),
              );
            },
          ),
        ),
      );
    },
  );
}
