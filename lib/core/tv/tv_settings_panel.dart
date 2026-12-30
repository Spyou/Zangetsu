import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/app_colors.dart';
import '../theme/app_text.dart';
import '../ui/performance_prefs.dart';
import 'low_end_device.dart';
import 'tv_focusable.dart';
import 'tv_list_focusable.dart';

const Color _kFocusFill = Color(0xFFF4F4F8);
const Color _kFocusText = Color(0xFF111117);
const Color _kFocusDim = Color(0xFF3D3D49);
const Color _kDim = Color(0xFFB2B2BE);

/// Marks the right-hand side of the TV settings screen. Settings rows, cards
/// and pages look for it and draw themselves the panel way; without it (every
/// phone screen, and full-width TV pages) they draw as they always have.
class TvSettingsPanel extends InheritedWidget {
  const TvSettingsPanel({
    super.key,
    required this.help,
    required this.open,
    required this.host,
    required super.child,
  });

  /// The line at the bottom of the panel: what the focused setting does.
  final ValueNotifier<String?> help;

  /// Opens a page, in the panel when it fits there and full width when not.
  final Future<void> Function(Widget page) open;

  /// The navigator around both panels, for pages that need the full width.
  final NavigatorState? Function() host;

  /// Shows the new [help] of a control whose text changed while it has focus:
  /// "OK to turn it off" after it was turned on.
  static void refreshHelp(BuildContext context, String? help) {
    final line = maybeOf(context)?.help;
    final shown = line?.value;
    if (line == null || shown == help) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Unless focus has moved on, and with it the line.
      if (context.mounted && line.value == shown) line.value = help;
    });
  }

  static TvSettingsPanel? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<TvSettingsPanel>();

  @override
  bool updateShouldNotify(TvSettingsPanel oldWidget) => false;
}

/// Whether the row around this widget has focus, so values and icons on it can
/// turn dark on the white highlight.
class TvSettingsRowFocus extends InheritedWidget {
  const TvSettingsRowFocus({
    super.key,
    required this.focused,
    required super.child,
  });

  final bool focused;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<TvSettingsRowFocus>()
          ?.focused ??
      false;

  @override
  bool updateShouldNotify(TvSettingsRowFocus oldWidget) =>
      focused != oldWidget.focused;
}

/// The current value at the end of a TV settings row, with an arrow when the
/// row opens something.
class TvSettingsValue extends StatelessWidget {
  const TvSettingsValue(this.text, {super.key, this.chevron = true});

  final String text;
  final bool chevron;

  @override
  Widget build(BuildContext context) {
    final inPanel = TvSettingsPanel.maybeOf(context) != null;
    final focused = TvSettingsRowFocus.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: inPanel
                ? AppText.body.copyWith(
                    fontSize: 15,
                    color: focused ? _kFocusDim : _kDim,
                  )
                : AppText.caption.copyWith(color: AppColors.textSecondary),
          ),
        ),
        if (chevron) ...[
          const SizedBox(width: 6),
          Icon(
            Icons.chevron_right_rounded,
            color: !inPanel
                ? AppColors.textTertiary
                : focused
                ? _kFocusDim
                : _kDim,
            size: 20,
          ),
        ],
      ],
    );
  }
}

/// One row of the TV settings panels. The focused row turns white; what it
/// does shows in the panel's help line instead of under the title.
class TvSettingsRow extends StatelessWidget {
  const TvSettingsRow({
    super.key,
    required this.title,
    this.icon,
    this.leading,
    this.detail,
    this.help,
    this.trailing,
    this.isOn,
    this.onTap,
    this.autofocus = false,
    this.focusNode,
    this.semanticLabel,
    this.selected = false,
    this.destructive = false,
    this.dim = false,
    this.height = 48,
    this.fontSize = 17,
  });

  final String title;
  final IconData? icon;
  final Widget? leading;

  /// A second line, only for lists of things (shows), not for settings.
  final String? detail;
  final String? help;
  final Widget? trailing;

  /// Draws a switch at the end, in place of [trailing], and tells TalkBack
  /// whether it is on.
  final bool? isOn;

  /// Null draws the row dimmed and leaves it out of D-pad focus.
  final VoidCallback? onTap;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? semanticLabel;

  /// The open category, while focus is in the other panel.
  final bool selected;
  final bool destructive;

  /// Greys the title of something that is switched off but still works.
  final bool dim;
  final double height;
  final double fontSize;

  Widget _row(bool focused) {
    final end = isOn == null
        ? trailing
        : TvSettingsSwitch(value: isOn!, enabled: onTap != null);
    final text = focused
        ? _kFocusText
        : destructive
        ? AppColors.accent
        : onTap == null || dim
        ? _kDim
        : Colors.white;
    return TvSettingsRowFocus(
      focused: focused,
      child: Container(
        constraints: BoxConstraints(minHeight: height),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        decoration: BoxDecoration(
          color: focused
              ? _kFocusFill
              : selected
              ? Colors.white.withValues(alpha: 0.11)
              : null,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            if (leading != null) ...[
              leading!,
              // A logo is wider than an icon; keeps the titles in one line.
              SizedBox(width: detail == null ? 7 : 14),
            ] else if (icon != null) ...[
              Icon(
                icon,
                size: 21,
                color: focused
                    ? _kFocusDim
                    : selected || destructive
                    ? AppColors.accent
                    : const Color(0xFFD6D6DF),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppText.body.copyWith(
                      color: text,
                      fontSize: fontSize,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (detail != null)
                    Text(
                      detail!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AppText.caption.copyWith(
                        color: focused ? _kFocusDim : _kDim,
                        fontSize: 13.5,
                      ),
                    ),
                ],
              ),
            ),
            if (end != null) ...[
              const SizedBox(width: 14),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 250),
                child: IconTheme.merge(
                  data: IconThemeData(color: focused ? _kFocusDim : _kDim),
                  child: end,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tap = onTap;
    if (tap == null) {
      if (isOn == null) return _row(false);
      return MergeSemantics(
        child: Semantics(toggled: isOn, enabled: false, child: _row(false)),
      );
    }
    final line = TvSettingsPanel.maybeOf(context)?.help;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (focused) {
        if (focused) line?.value = help;
      },
      child: TvListFocusable(
        variant: TvFocusVariant.none,
        autofocus: autofocus,
        focusNode: focusNode,
        semanticLabel: semanticLabel ?? title,
        onTap: tap,
        builder: (focused) {
          if (focused) TvSettingsPanel.refreshHelp(context, help);
          return Semantics(
            toggled: isOn,
            child: ExcludeSemantics(child: _row(focused)),
          );
        },
      ),
    );
  }
}

/// The switch drawn on a [TvSettingsRow]. OK on the row flips it.
class TvSettingsSwitch extends StatelessWidget {
  const TvSettingsSwitch({super.key, required this.value, this.enabled = true});

  final bool value;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Opacity(
      opacity: enabled ? 1 : 0.45,
      child: AnimatedContainer(
        duration: duration,
        width: 44,
        height: 25,
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: value
              ? AppColors.accent
              : TvSettingsRowFocus.of(context)
              ? const Color(0xFFB4B4BF)
              : Colors.white.withValues(alpha: 0.21),
          borderRadius: BorderRadius.circular(13),
        ),
        child: AnimatedAlign(
          duration: duration,
          alignment: value ? Alignment.centerRight : Alignment.centerLeft,
          child: const DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
            ),
            child: SizedBox(width: 19, height: 19),
          ),
        ),
      ),
    );
  }
}

/// Heading of a group of rows in the panel.
class TvSettingsHeading extends StatelessWidget {
  const TvSettingsHeading(this.label, {super.key, this.first = false});

  final String label;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(14, first ? 4 : 16, 14, 6),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: AppText.body.copyWith(
          fontSize: 14,
          fontWeight: FontWeight.w500,
          color: _kDim,
        ),
      ),
    ),
  );
}

/// A page inside the right panel: its title, then [body] filling the rest.
class TvSettingsPanelPage extends StatefulWidget {
  const TvSettingsPanelPage({
    super.key,
    required this.title,
    required this.body,
    this.top,
    this.root = false,
  });

  final String title;
  final Widget body;

  /// Stays in place above the scrolling [body].
  final Widget? top;

  /// A category itself, not a page opened from one. No back arrow, and focus
  /// is moved in by the settings screen rather than on open.
  final bool root;

  @override
  State<TvSettingsPanelPage> createState() => _TvSettingsPanelPageState();
}

class _TvSettingsPanelPageState extends State<TvSettingsPanelPage> {
  /// Whether rows are hidden above and below, which is where the fade goes.
  final _edges = ValueNotifier<(bool, bool)>((false, false));

  @override
  void initState() {
    super.initState();
    if (widget.root) return;
    // A microtask later, so a row's own autofocus is applied first.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => scheduleMicrotask(_focusFirstRow),
    );
  }

  void _focusFirstRow() {
    if (!mounted) return;
    final help = TvSettingsPanel.maybeOf(context)?.help;
    final scope = FocusScope.of(context);
    final focused = scope.focusedChild;
    help?.value = focused?.context
        ?.findAncestorWidgetOfExactType<TvSettingsRow>()
        ?.help;
    if (focused != null) return;
    scope.traversalDescendants
        .where((n) => n.canRequestFocus)
        .firstOrNull
        ?.requestFocus();
  }

  @override
  void dispose() {
    _edges.dispose();
    super.dispose();
  }

  bool _onMetrics(ScrollMetrics m) {
    if (m.axis == Axis.vertical) {
      _edges.value = (m.extentBefore > 1, m.extentAfter > 1);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final body = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _onMetrics(n.metrics),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => _onMetrics(n.metrics),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: widget.body,
        ),
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(26, 18, 26, 14),
          child: Row(
            children: [
              if (!widget.root)
                Transform.translate(
                  offset: const Offset(-8, 0),
                  child: GestureDetector(
                    excludeFromSemantics: true,
                    onTap: () => Navigator.of(context).maybePop(),
                    child: const Icon(
                      Icons.chevron_left_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                  ),
                ),
              Expanded(
                child: Text(
                  widget.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AppText.title.copyWith(
                    fontSize: 23,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: Colors.white,
                  ),
                ),
              ),
            ],
          ),
        ),
        ?widget.top,
        Expanded(
          // The fade needs an extra layer on every scrolled frame, which weak
          // TVs can't spare; there the list just ends at the edge.
          child: PerformancePrefs.enabled || LowEndDevice.isLowEnd
              ? body
              : ValueListenableBuilder<(bool, bool)>(
                  valueListenable: _edges,
                  builder: (context, edges, child) => ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (rect) => LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        edges.$1 ? Colors.transparent : Colors.black,
                        Colors.black,
                        Colors.black,
                        edges.$2 ? Colors.transparent : Colors.black,
                      ],
                      stops: [
                        0,
                        (24 / rect.height).clamp(0.0, 0.5),
                        1 - (28 / rect.height).clamp(0.0, 0.5),
                        1,
                      ],
                    ).createShader(rect),
                    child: child,
                  ),
                  child: body,
                ),
        ),
      ],
    );
  }
}

/// A short slide and fade between pages of the panel. The panels are see
/// through, so the page underneath fades away instead of being covered.
class TvPanelRoute<T> extends PageRouteBuilder<T> {
  TvPanelRoute({required WidgetBuilder builder, super.settings})
    : super(
        transitionDuration: const Duration(milliseconds: 200),
        reverseTransitionDuration: const Duration(milliseconds: 160),
        pageBuilder: (context, _, _) => builder(context),
        transitionsBuilder: (context, animation, secondary, child) {
          if (MediaQuery.disableAnimationsOf(context)) return child;
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween(
                begin: const Offset(0.06, 0),
                end: Offset.zero,
              ).animate(curved),
              child: tvPanelFadeUnder(secondary, child),
            ),
          );
        },
      );
}

/// Fades [child] out in the first half of the page above it opening.
Widget tvPanelFadeUnder(Animation<double> secondary, Widget child) =>
    FadeTransition(
      opacity: secondary.drive(
        Tween<double>(
          begin: 1,
          end: 0,
        ).chain(CurveTween(curve: const Interval(0, 0.5))),
      ),
      child: child,
    );

/// Picks one of [options] in the panel that [navigator] belongs to. Two
/// choices flip straight to the other one; more open a list.
Future<T?> pickInTvPanel<T>(
  NavigatorState navigator, {
  required String title,
  required List<(T, String)> options,
  required T current,
  String? help,
  Map<T, String> optionHelp = const {},
}) {
  if (options.length == 2) {
    return Future.value(
      options[0].$1 == current ? options[1].$1 : options[0].$1,
    );
  }
  final hasCurrent = options.any((o) => o.$1 == current);
  return navigator.push<T>(
    TvPanelRoute<T>(
      builder: (context) => TvSettingsPanelPage(
        title: title,
        body: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 12),
          child: Column(
            children: [
              for (final (i, (value, label)) in options.indexed)
                TvSettingsRow(
                  title: label,
                  help: optionHelp[value] ?? help,
                  autofocus: hasCurrent ? value == current : i == 0,
                  trailing: value == current
                      ? Builder(
                          builder: (context) => Icon(
                            Icons.check_rounded,
                            size: 21,
                            color: TvSettingsRowFocus.of(context)
                                ? _kFocusDim
                                : AppColors.accent,
                          ),
                        )
                      : null,
                  onTap: () => Navigator.of(context).pop(value),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}
