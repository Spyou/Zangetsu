// Shared chrome widgets for both readers (manga + novel) — restyles the
// top/bottom bars and settings sheets to match the player's own polish (see
// _SheetSurface/_SheetSectionHeader and the top/bottom control scrims in
// player_screen.dart). Pure presentation: no reader state or behavior lives
// here, callers wire every callback through unchanged.

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/di/injector.dart';
import '../../core/reading/reader_prefs.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/performance_prefs.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import '../settings/settings_controls.dart';

/// Chapter/page progress slider — rounded track, white thumb on the accent
/// colour, the same visual weight as the player's main scrubber
/// (SliderTheme-wrapped, see player_screen.dart's `_slider`/main scrub bar).
/// A pure restyle: every value/callback passes straight through to a real
/// [Slider], so a caller's existing wiring (`onChangeStart`/`onChanged`/
/// `onChangeEnd`, a `ValueListenableBuilder` around `value`, etc.) is
/// untouched.
class ReaderSlider extends StatelessWidget {
  const ReaderSlider({
    super.key,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.onChangeStart,
    required this.onChanged,
    this.onChangeEnd,
  });

  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChangeStart;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return SliderTheme(
      data: SliderTheme.of(context).copyWith(
        activeTrackColor: AppColors.accent,
        inactiveTrackColor: Colors.white24,
        thumbColor: Colors.white,
        overlayColor: AppColors.accentSoft,
        // Pill-style: a fat, fully-rounded capsule track (rounded end caps)
        // instead of the thin default line — reads like a modern scrubber.
        trackHeight: 7,
        trackShape: const RoundedRectSliderTrackShape(),
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 8),
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
      ),
      child: Slider(
        value: value,
        min: min,
        max: max,
        divisions: divisions,
        onChangeStart: onChangeStart,
        onChanged: onChanged,
        onChangeEnd: onChangeEnd,
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Floating pill chrome
// ---------------------------------------------------------------------------
// The bars float as rounded pills over the page. Inside a [ReaderBar] with
// glass on they are glass, tinted dark because a page can be pure white one
// moment and near-black the next. Everywhere else (glass off, Performance
// mode, the auto-scroll button that sits over a moving page) they are solid.

/// One height for every top-bar pill. The round buttons and the centre title
/// pill MUST match: they sit in the same row, and a taller centre pill makes
/// the row look lopsided and crowds the status bar.
const double kReaderPillHeight = 50;

/// Opaque fill shared by every pill. Slightly lighter than the app background
/// so a pill still reads as a raised surface on a black page.
const Color _kPillFill = Color(0xFF15151B);
const Color _kPillBorder = Color(0x1AFFFFFF);

/// Deliberately faint. A heavy shadow looks like depth over a white manga
/// page but turns into a visible dark smudge around the pill on a black one —
/// and a reader page is black far more often. Enough to lift the pill off a
/// bright page, not enough to halo on a dark one; the border does the rest.
const List<BoxShadow> _kPillShadow = [
  BoxShadow(color: Color(0x33000000), blurRadius: 8, offset: Offset(0, 2)),
];

/// Slides a reader bar in and out, and draws its pills in one glass layer.
///
/// Slides rather than fades: glass reads what is behind it, and under any
/// Opacity it reads an empty layer instead of the page. Fully hidden, the bar
/// is not painted at all, so reading never pays for the glass.
class ReaderBar extends StatefulWidget {
  const ReaderBar({
    super.key,
    required this.visible,
    required this.top,
    required this.child,
  });

  final bool visible;

  /// A top bar leaves upwards, a bottom bar downwards.
  final bool top;
  final Widget child;

  @override
  State<ReaderBar> createState() => _ReaderBarState();
}

class _ReaderBarState extends State<ReaderBar>
    with SingleTickerProviderStateMixin {
  late final _shown = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
    value: widget.visible ? 1 : 0,
  );
  late final _slide = Tween(
    begin: Offset(0, widget.top ? -1 : 1),
    end: Offset.zero,
  ).animate(CurvedAnimation(parent: _shown, curve: Curves.easeOutCubic));

  @override
  void didUpdateWidget(ReaderBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      widget.visible ? _shown.forward() : _shown.reverse();
    }
  }

  @override
  void dispose() {
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var child = widget.child;
    final glass =
        !PerformancePrefs.enabled &&
        sl.isRegistered<ReaderPrefs>() &&
        sl<ReaderPrefs>().readerGlass;
    if (glass) {
      final base = resolveFloatingGlassStyle(context);
      final settings = base.settings.copyWith(glassColor: _kGlassTint);
      child = AdaptiveLiquidGlassLayer(
        settings: settings,
        quality: base.quality,
        blendAmount: 0, // neighbours stay separate shapes
        child: _ReaderGlass(
          settings: settings,
          quality: base.quality,
          child: child,
        ),
      );
    }
    return IgnorePointer(
      ignoring: !widget.visible,
      // Sliding must not redraw the page behind it.
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _shown,
          builder: (context, child) =>
              Offstage(offstage: _shown.isDismissed, child: child),
          child: SlideTransition(position: _slide, child: child),
        ),
      ),
    );
  }
}

/// Dark enough that white text reads on a white page.
const Color _kGlassTint = Color(0x99121218);

/// Tells the pills below it that they share a glass layer.
class _ReaderGlass extends InheritedWidget {
  const _ReaderGlass({
    required this.settings,
    required this.quality,
    required super.child,
  });

  final LiquidGlassSettings settings;
  final GlassQuality quality;

  @override
  bool updateShouldNotify(_ReaderGlass old) =>
      settings != old.settings || quality != old.quality;
}

/// Shared pill surface — used for the round buttons, the title pill and the
/// bottom bar so all three can never drift apart.
class ReaderPillSurface extends StatelessWidget {
  const ReaderPillSurface({
    super.key,
    required this.child,
    required this.radius,
    this.padding = EdgeInsets.zero,
    this.onTap,
  });

  final Widget child;
  final double radius;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final r = BorderRadius.circular(radius);
    final content = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: r,
        child: Padding(padding: padding, child: child),
      ),
    );
    final glass = context.dependOnInheritedWidgetOfExactType<_ReaderGlass>();
    if (glass != null) {
      return GlassContainer(
        settings: glass.settings,
        quality: glass.quality,
        shape: LiquidRoundedRectangle(borderRadius: radius),
        child: content,
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: _kPillFill,
        borderRadius: r,
        border: Border.all(color: _kPillBorder),
        boxShadow: _kPillShadow,
      ),
      child: content,
    );
  }
}

/// Round icon button in its own pill (back / overflow).
class ReaderPillIconButton extends StatelessWidget {
  const ReaderPillIconButton({
    super.key,
    required this.icon,
    required this.onTap,
    this.tooltip,
    this.size = kReaderPillHeight,
    this.active = false,
  });

  final IconData icon;

  /// Null dims the button and makes it do nothing.
  final VoidCallback? onTap;
  final bool active;
  final String? tooltip;
  final double size;

  @override
  Widget build(BuildContext context) {
    final button = SizedBox(
      width: size,
      height: size,
      child: ReaderPillSurface(
        radius: size / 2,
        onTap: onTap,
        child: Center(
          child: Icon(
            icon,
            color: active
                ? AppColors.accent
                : Colors.white.withValues(alpha: onTap == null ? 0.3 : 1),
            size: 21,
          ),
        ),
      ),
    );
    // Labelled for TalkBack: an icon-only round button is otherwise an
    // unnamed tap target, which is exactly the gap flagged on the player.
    return tooltip == null
        ? button
        : Tooltip(
            message: tooltip!,
            child: Semantics(
              button: true,
              enabled: onTap != null,
              label: tooltip,
              child: button,
            ),
          );
  }
}

/// Centre pill naming the chapter, on up to two lines. Tapping it opens the
/// chapter list; the small arrow says so. The chapter number is not here: the
/// bottom bar has it.
class ReaderTitlePill extends StatelessWidget {
  const ReaderTitlePill({
    super.key,
    required this.title,
    required this.semanticsLabel,
    required this.onTap,
  });

  final String title;
  final String semanticsLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // MergeSemantics, NOT Semantics+ExcludeSemantics: excluding the subtree
    // also throws away the InkWell's tap ACTION, leaving a node that reads as
    // a button but exposes nothing to activate — it announces as a label and
    // TalkBack can't press it. Merging instead folds the Text into one node
    // while keeping the tap.
    return MergeSemantics(
      child: Semantics(
        button: true,
        label: semanticsLabel,
        child: SizedBox(
          width: double.infinity,
          height: kReaderPillHeight,
          child: ReaderPillSurface(
            radius: kReaderPillHeight / 2,
            onTap: onTap,
            padding: const EdgeInsetsDirectional.only(start: 14, end: 8),
            child: Row(
              children: [
                Expanded(
                  // The pill's height is fixed, so huge system text would
                  // spill out of it.
                  child: MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.2,
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: AppText.body.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                        height: 1.15,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.expand_more_rounded,
                  color: Colors.white70,
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The bottom controls, in either layout. Every action sits in one place only:
/// comments moves to the top row in the one-bar layout, so it is not shown
/// here then.
class ReaderBottomControls extends StatelessWidget {
  const ReaderBottomControls({
    super.key,
    required this.progress,
    required this.onPrev,
    required this.onNext,
    required this.bookmarked,
    required this.onBookmark,
    required this.onComments,
    required this.settingsIcon,
    required this.onSettings,
  });

  /// The chapter number and the bar or slider under it.
  final Widget progress;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;
  final bool bookmarked;
  final VoidCallback? onBookmark;
  final VoidCallback? onComments;
  final IconData settingsIcon;
  final VoidCallback onSettings;

  static bool get oneBar => sl<ReaderPrefs>().readerLayout == 'bar';

  /// How much of the screen the controls cover above the safe area.
  static double get height =>
      oneBar ? 12 + 56 : 12 + kReaderPillHeight * 2 + _gap;
  static const double _gap = 9;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final bookmark = (
      icon: bookmarked ? Icons.bookmark_rounded : Icons.bookmark_border_rounded,
      label: bookmarked ? l.readerRemoveBookmark : l.readerBookmarkSpot,
    );
    if (oneBar) {
      Widget flat(
        IconData icon,
        String tooltip,
        VoidCallback? onTap, {
        bool active = false,
      }) => IconButton(
        tooltip: tooltip,
        onPressed: onTap,
        icon: Icon(
          icon,
          color: active
              ? AppColors.accent
              : Colors.white.withValues(alpha: onTap == null ? 0.3 : 1),
        ),
      );
      return ReaderPillSurface(
        radius: 28,
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
        child: Row(
          children: [
            flat(Icons.skip_previous_rounded, l.previousChapter, onPrev),
            flat(bookmark.icon, bookmark.label, onBookmark, active: bookmarked),
            Expanded(child: progress),
            flat(settingsIcon, l.readerSettings, onSettings),
            flat(Icons.skip_next_rounded, l.nextChapter, onNext),
          ],
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            ReaderPillIconButton(
              icon: bookmark.icon,
              tooltip: bookmark.label,
              onTap: onBookmark,
              active: bookmarked,
            ),
            if (onComments != null)
              ReaderPillIconButton(
                icon: CupertinoIcons.chat_bubble_2,
                tooltip: l.watchComments,
                onTap: onComments,
              ),
          ],
        ),
        const SizedBox(height: _gap),
        Row(
          children: [
            ReaderPillIconButton(
              icon: Icons.skip_previous_rounded,
              tooltip: l.previousChapter,
              onTap: onPrev,
            ),
            const SizedBox(width: _gap),
            Expanded(
              child: SizedBox(
                height: kReaderPillHeight,
                child: ReaderPillSurface(
                  radius: kReaderPillHeight / 2,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: progress,
                ),
              ),
            ),
            const SizedBox(width: _gap),
            ReaderPillIconButton(
              icon: settingsIcon,
              tooltip: l.readerSettings,
              onTap: onSettings,
            ),
            const SizedBox(width: _gap),
            ReaderPillIconButton(
              icon: Icons.skip_next_rounded,
              tooltip: l.nextChapter,
              onTap: onNext,
            ),
          ],
        ),
      ],
    );
  }
}

/// "Chapter 21 / 58" over a [slider], or over a bar that only shows [value]
/// where there is nothing to seek to.
class ReaderProgressLabel extends StatelessWidget {
  const ReaderProgressLabel({
    super.key,
    required this.label,
    this.slider,
    this.value,
  });

  final String label;
  final Widget? slider;
  final double? value;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: AppText.caption.copyWith(
            color: Colors.white.withValues(alpha: 0.85),
            fontSize: 11.5,
            height: 1.2,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ),
      if (slider != null)
        SizedBox(height: 28, child: slider)
      else if (value != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
          child: ExcludeSemantics(
            child: LinearProgressIndicator(
              value: value!.clamp(0, 1),
              minHeight: 4,
              borderRadius: BorderRadius.circular(2),
              color: AppColors.accent,
              backgroundColor: Colors.white24,
            ),
          ),
        ),
    ],
  );
}

/// Material 3 bottom sheet: docked to the bottom edge, 28px top corners, the
/// same surface and controls as the app's Settings.
/// Open with `showModalBottomSheet(backgroundColor: Colors.transparent,
/// isScrollControlled: true, builder: (_) => ReaderSheetShell(...))`.
class ReaderSheetShell extends StatelessWidget {
  const ReaderSheetShell({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.bottomCenter,
    heightFactor: 1,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: SettingsPresentation(
        child: SettingsControls(
          child: Builder(
            builder: (context) {
              final theme = Theme.of(context);
              return Theme(
                data: theme.copyWith(
                  sliderTheme: theme.sliderTheme.copyWith(
                    trackHeight: 14,
                    trackGap: 6,
                    trackShape: const GappedSliderTrackShape(),
                    thumbShape: const HandleThumbShape(),
                    thumbSize: const WidgetStatePropertyAll(Size(4, 32)),
                  ),
                  switchTheme: theme.switchTheme.copyWith(
                    thumbIcon: WidgetStateProperty.resolveWith(
                      (states) => states.contains(WidgetState.selected)
                          ? Icon(Icons.check_rounded, color: AppColors.accent)
                          : null,
                    ),
                  ),
                ),
                child: Material(
                  color: SettingsPresentation.sheetColor(context),
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(28),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: child,
                ),
              );
            },
          ),
        ),
      ),
    ),
  );
}

/// The small bar at the top of a sheet.
Widget readerSheetHandle() => Center(
  child: Container(
    margin: const EdgeInsets.symmetric(vertical: 10),
    width: 32,
    height: 4,
    decoration: BoxDecoration(
      color: AppColors.textSecondary.withValues(alpha: 0.5),
      borderRadius: BorderRadius.circular(2),
    ),
  ),
);

/// Standard reader-sheet body: grabber, title, then your rows.
///
/// Hand-rolling this per sheet is how they drift — the first two I wrote
/// missed the grabber, the safe area, the height cap and the scroll view, so
/// they overflowed on a short screen.
Widget readerSheetBody({
  required BuildContext context,
  required String title,
  String? subtitle,
  required List<Widget> children,
}) {
  return ReaderSheetShell(
    child: SafeArea(
      top: false,
      child: ConstrainedBox(
        // Capped and scrollable: a sheet that grows past the screen just
        // overflows, and Flutter paints the yellow stripes over the content.
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                readerSheetHandle(),
                Text(title, style: AppText.headline),
                if (subtitle != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      subtitle,
                      style: AppText.caption.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ),
                ...children,
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// Small accent heading over a group of rows.
Widget readerSheetSection(String label) {
  return Padding(
    padding: const EdgeInsetsDirectional.fromSTEB(12, 18, 12, 8),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: AppText.caption.copyWith(
          color: AppColors.accent,
          fontSize: 13,
          fontWeight: FontWeight.w600,
        ),
      ),
    ),
  );
}

/// Equal-width option picker, drawn as a Material 3 connected button group:
/// the picked one is a filled pill, the rest are tonal with tight corners.
/// Prefers one row, and drops to two only when the labels don't fit.
class ReaderSegmentedControl extends StatelessWidget {
  const ReaderSegmentedControl({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
    this.enabled = true,
  });

  /// Each segment's underlying value + display label. `selected` is compared
  /// against `value`, never `label`.
  final List<({String value, String label})> options;
  final String selected;
  final ValueChanged<String> onSelect;
  final bool enabled;

  static final _labelStyle = TextStyle(
    fontFamily: AppText.fontFamily,
    fontFamilyFallback: AppText.fontFamilyFallback,
    fontSize: 13,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // The segments share the width equally, so the WIDEST label decides.
        var widest = 0.0;
        for (final o in options) {
          final painter = TextPainter(
            text: TextSpan(text: o.label, style: _labelStyle),
            textDirection: TextDirection.ltr,
            textScaler: MediaQuery.textScalerOf(context),
            maxLines: 1,
          )..layout();
          if (painter.width > widest) widest = painter.width;
          painter.dispose();
        }
        final natural = (widest + 18) * options.length;
        if (options.length <= 2 || natural <= constraints.maxWidth) {
          return _row(context, options);
        }
        final mid = (options.length / 2).ceil();
        return Column(
          children: [
            _row(context, options.sublist(0, mid)),
            const SizedBox(height: 4),
            _row(context, options.sublist(mid)),
          ],
        );
      },
    );
  }

  Widget _row(
    BuildContext context,
    List<({String value, String label})> opts,
  ) => Row(
    children: [
      for (var i = 0; i < opts.length; i++) ...[
        if (i > 0) const SizedBox(width: 3),
        Expanded(
          child: _segment(
            context,
            opts[i],
            first: i == 0,
            last: i == opts.length - 1,
          ),
        ),
      ],
    ],
  );

  Widget _segment(
    BuildContext context,
    ({String value, String label}) o, {
    required bool first,
    required bool last,
  }) {
    final isSelected = o.value == selected;
    final scheme = Theme.of(context).colorScheme;
    const full = Radius.circular(22);
    const tight = Radius.circular(8);
    final onAccent = AppColors.accent.computeLuminance() > .4
        ? Colors.black
        : Colors.white;
    return Semantics(
      button: true,
      selected: isSelected,
      inMutuallyExclusiveGroup: true,
      child: Material(
        color: isSelected
            ? AppColors.accent
            : scheme.onSurface.withValues(alpha: 0.09),
        borderRadius: isSelected
            ? const BorderRadius.all(full)
            : BorderRadiusDirectional.horizontal(
                start: first ? full : tight,
                end: last ? full : tight,
              ).resolve(Directionality.of(context)),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: enabled ? () => onSelect(o.value) : null,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Text(
              o.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: _labelStyle.copyWith(
                color: isSelected
                    ? onAccent
                    : scheme.onSurface.withValues(alpha: 0.8),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One setting row inside a [readerSheetGroup]: an icon + label, an optional
/// [trailing] widget on the same line, and the row's own control — a
/// [ReaderSegmentedControl], a `Slider`, or nothing — on the line below.
Widget readerSheetRow({
  Key? key,
  required IconData icon,
  required String label,
  String? subtitle,
  Widget? trailing,
  Widget? child,

  /// Makes the whole row tappable. Rows with a slider or a picker leave this
  /// null; the control is the tap target there.
  VoidCallback? onTap,
}) => SettingsPieceRow(
  key: key,
  onTap: onTap,
  padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 14),
  leading: Icon(icon, size: 22, color: AppColors.textSecondary),
  trailing: trailing,
  bottom: child == null
      ? null
      : Padding(padding: const EdgeInsets.only(top: 10), child: child),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(
        label,
        style: AppText.body.copyWith(
          color: AppColors.textPrimary,
          fontSize: 15,
          fontWeight: FontWeight.w500,
        ),
      ),
      if (subtitle != null)
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: Text(
            subtitle,
            style: AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
    ],
  ),
);

/// An on/off row. The whole row flips it, not just the switch.
Widget readerSwitchRow({
  Key? key,
  required IconData icon,
  required String label,
  String? subtitle,
  required bool value,
  required ValueChanged<bool> onChanged,
}) => MergeSemantics(
  key: key,
  child: readerSheetRow(
    icon: icon,
    label: label,
    subtitle: subtitle,
    onTap: () => onChanged(!value),
    trailing: Switch(value: value, onChanged: onChanged),
  ),
);

/// A slider row with its value at the end of the title line.
Widget readerSliderRow({
  required IconData icon,
  required String label,
  required double value,
  required double min,
  required double max,
  required String Function(double) format,
  required ValueChanged<double> onChanged,
  ValueChanged<double>? onChangeEnd,
  int? divisions,
  Widget? trailing,
}) => readerSheetRow(
  icon: icon,
  label: label,
  trailing:
      trailing ??
      Text(
        format(value),
        style: AppText.caption.copyWith(
          color: AppColors.textPrimary,
          fontSize: 13.5,
          fontWeight: FontWeight.w600,
          fontFeatures: const [FontFeature.tabularFigures()],
        ),
      ),
  child: SizedBox(
    height: 36,
    child: Slider(
      padding: EdgeInsets.zero,
      value: value.clamp(min, max),
      min: min,
      max: max,
      divisions: divisions,
      semanticFormatterCallback: format,
      onChanged: onChanged,
      onChangeEnd: onChangeEnd,
    ),
  ),
);

/// Groups rows the way the app's Settings does: one rounded block, each row
/// its own piece.
Widget readerSheetGroup(List<Widget> rows) =>
    SettingsCard(margin: EdgeInsets.zero, children: rows);

/// A reader's settings: a title, tabs, and one scrolling page per tab.
///
/// A fixed height just over half the screen, so the page stays in view above
/// it while you change how it looks, and tabs don't make it jump.
class ReaderSettingsSheet extends StatelessWidget {
  const ReaderSettingsSheet({super.key, required this.tabs});

  final List<({String label, List<Widget> children})> tabs;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return ReaderSheetShell(
      child: SizedBox(
        height: size.height * (size.height < 500 ? 0.9 : 0.6),
        child: DefaultTabController(
          length: tabs.length,
          child: Column(
            children: [
              readerSheetHandle(),
              Text(
                context.l10n.readerSettings,
                style: AppText.headline.copyWith(fontSize: 18),
              ),
              TabBar(
                indicatorColor: AppColors.accent,
                labelColor: AppColors.accent,
                unselectedLabelColor: AppColors.textSecondary,
                dividerColor: SettingsPresentation.dividerColor(context),
                labelStyle: AppText.body.copyWith(fontWeight: FontWeight.w600),
                tabs: [for (final t in tabs) Tab(text: t.label)],
              ),
              Expanded(
                child: TabBarView(
                  children: [
                    for (final t in tabs)
                      SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          0,
                          16,
                          MediaQuery.paddingOf(context).bottom + 20,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: t.children,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The rows both readers share: what shows while reading, and the buttons.
/// [apply] runs the change and rebuilds the sheet and the page behind it.
List<Widget> readerLookRows(
  BuildContext context,
  ReaderPrefs prefs,
  void Function(VoidCallback change) apply,
) {
  final l = context.l10n;
  return [
    readerSheetSection(l.readerButtons),
    readerSheetGroup([
      readerSheetRow(
        icon: Icons.dashboard_customize_outlined,
        label: l.readerButtonLayout,
        child: ReaderSegmentedControl(
          options: [
            (value: 'round', label: l.readerLayoutRound),
            (value: 'bar', label: l.readerLayoutBar),
          ],
          selected: prefs.readerLayout,
          onSelect: (v) => apply(() => prefs.setReaderLayout(v)),
        ),
      ),
      // Performance mode turns glass off everywhere, so the switch would do
      // nothing.
      if (!PerformancePrefs.enabled)
        readerSwitchRow(
          icon: Icons.blur_on_rounded,
          label: l.readerGlassButtons,
          subtitle: l.readerGlassButtonsHint,
          value: prefs.readerGlass,
          onChanged: (v) => apply(() => prefs.setReaderGlass(v)),
        ),
    ]),
  ];
}

/// Small accent-tinted pill flagging that a row's control is a per-series
/// override rather than the global default — replaces the old loose
/// "· this title" caption under the manga reader's Direction/Fit rows.
Widget readerOverrideTag(BuildContext context) {
  return Container(
    margin: const EdgeInsetsDirectional.only(start: 8),
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: AppColors.accent.withValues(alpha: 0.16),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Text(
      context.l10n.thisTitle,
      style: AppText.caption.copyWith(
        color: AppColors.accent,
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        height: 1,
      ),
    ),
  );
}

/// The ribbon hanging from the top edge of a bookmarked spot.
class ReaderRibbon extends StatelessWidget {
  const ReaderRibbon({super.key, required this.visible});

  final bool visible;

  @override
  Widget build(BuildContext context) => PositionedDirectional(
    end: 28,
    top: 0,
    child: IgnorePointer(
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, -1.1),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: ClipPath(
          clipper: const _RibbonClip(),
          child: Container(
            width: 20,
            height: MediaQuery.paddingOf(context).top + 26,
            color: AppColors.accent,
          ),
        ),
      ),
    ),
  );
}

class _RibbonClip extends CustomClipper<Path> {
  const _RibbonClip();

  @override
  Path getClip(Size size) => Path()
    ..lineTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(size.width / 2, size.height - 8)
    ..lineTo(0, size.height)
    ..close();

  @override
  bool shouldReclip(_RibbonClip oldClipper) => false;
}
