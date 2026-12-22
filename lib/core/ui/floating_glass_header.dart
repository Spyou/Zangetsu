import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../app_mode.dart';
import '../di/injector.dart';
import '../theme/app_text.dart';
import '../theme/theme_controller.dart';
import 'liquid_nav_glass.dart';
import 'glass_prefs.dart';
import 'nav_prefs.dart';
import 'performance_prefs.dart';
import 'settings_widgets.dart';

bool get useMobileGlassHeader =>
    !sl.isRegistered<AppMode>() || !sl<AppMode>().isTv;

class FloatingGlassStyle {
  const FloatingGlassStyle({
    required this.settings,
    required this.quality,
    required this.isLight,
    required this.foreground,
    required this.accent,
  });

  final LiquidGlassSettings settings;
  final GlassQuality quality;
  final bool isLight;
  final Color foreground;
  final Color accent;
}

FloatingGlassStyle resolveFloatingGlassStyle(
  BuildContext context, {
  double scrollProgress = 0.0,
}) {
  final navPrefs = sl.isRegistered<NavPrefs>() ? sl<NavPrefs>() : null;
  final glassTint = navPrefs?.glassTint ?? NavPrefs.defaultGlassTint;
  final glassVisibility = navPrefs?.glassVisibility ?? 0.0;
  final glassQuality = navPrefs?.glassQuality ?? NavPrefs.defaultGlassQuality;
  final glassBlurEnabled = navPrefs?.glassBlurEnabled ?? true;
  // Keep the shader settings identical within each scroll state.
  final scrollTint = scrollProgress >= 0.5 ? 0.14 : 0.0;
  final effectiveVisibility = (glassVisibility + scrollTint).clamp(0.0, 1.0);
  final baseGlass = liquidNavGlassSettings(
    glassTint,
    extraBlur: glassBlurEnabled,
    glassVisibility: effectiveVisibility,
  );
  final theme = Theme.of(context);
  final scheme = theme.colorScheme;
  final isLight = theme.brightness == Brightness.light;
  final accent = SettingsPresentation.accent(
    context,
    theme.scaffoldBackgroundColor,
  );
  final tintedColor = isLight
      ? Color.lerp(
          scheme.surfaceContainerLowest.withValues(alpha: 0.72),
          baseGlass.glassColor,
          (effectiveVisibility * 0.45).clamp(0.0, 0.45),
        )!
      : Color.alphaBlend(accent.withValues(alpha: 0.06), baseGlass.glassColor);
  return FloatingGlassStyle(
    settings: baseGlass.copyWith(glassColor: tintedColor),
    quality: glassQuality,
    isLight: isLight,
    foreground: scheme.onSurface,
    accent: accent,
  );
}

Listenable _glassListenable() {
  final navPrefs = sl.isRegistered<NavPrefs>() ? sl<NavPrefs>() : null;
  return Listenable.merge([
    ?navPrefs,
    ThemeController.revision,
    PerformancePrefs.revision,
    GlassPrefs.revision,
  ]);
}

/// Draws every glass piece under it in one pass. The costly part of glass is
/// paid once per layer, so a bar's pieces belong in the same one.
class _SharedGlassLayer extends InheritedWidget {
  const _SharedGlassLayer({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SharedGlassLayer>() != null;

  static Widget wrap({required double scrollProgress, required Widget child}) =>
      ListenableBuilder(
        listenable: _glassListenable(),
        child: child,
        builder: (context, child) {
          if (PerformancePrefs.enabled || !GlassPrefs.glass) return child!;
          final style = resolveFloatingGlassStyle(
            context,
            scrollProgress: scrollProgress,
          );
          return AdaptiveLiquidGlassLayer(
            settings: style.settings,
            quality: style.quality,
            // Neighbours stay separate shapes instead of melting together.
            blendAmount: 0,
            // Room for the press stretch.
            clipExpansion: const EdgeInsets.all(20),
            child: _SharedGlassLayer(child: child!),
          );
        },
      );

  @override
  bool updateShouldNotify(_SharedGlassLayer oldWidget) => false;
}

class _GlassClusterScope extends InheritedWidget {
  const _GlassClusterScope({
    required this.scrollProgress,
    required super.child,
  });

  final double scrollProgress;

  static _GlassClusterScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_GlassClusterScope>();

  @override
  bool updateShouldNotify(_GlassClusterScope oldWidget) =>
      scrollProgress != oldWidget.scrollProgress;
}

/// Soft vertical gradient scrim that fades in as scroll offset rises above 0.
class FloatingGlassTopScrim extends StatelessWidget {
  const FloatingGlassTopScrim({
    super.key,
    required this.scrollProgress,
    this.height,
    this.color,
    this.featherOnly = false,
  });

  final double scrollProgress;
  final double? height;
  final Color? color;
  final bool featherOnly;

  @override
  Widget build(BuildContext context) {
    final progress = scrollProgress.clamp(0.0, 1.0);
    if (progress <= 0.001) return const SizedBox.shrink();
    final base = color ?? Theme.of(context).colorScheme.surface;
    final totalHeight = height ?? MediaQuery.paddingOf(context).top + 76.0;
    return IgnorePointer(
      child: SizedBox(
        height: totalHeight,
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: featherOnly
                  ? [
                      base.withValues(alpha: 0.94 * progress),
                      base.withValues(alpha: 0.45 * progress),
                      base.withValues(alpha: 0.0),
                    ]
                  : [
                      base.withValues(alpha: 0.92 * progress),
                      base.withValues(alpha: 0.56 * progress),
                      base.withValues(alpha: 0.0),
                    ],
              stops: featherOnly
                  ? const [0.0, 0.48, 1.0]
                  : const [0.0, 0.58, 1.0],
            ),
          ),
        ),
      ),
    );
  }
}

/// Keeps the header still while content scrolls under it (no vertical drift).
class FloatingGlassMotion extends StatelessWidget {
  const FloatingGlassMotion({
    super.key,
    required this.scrollProgress,
    required this.child,
  });

  final double scrollProgress;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// Performance mode stand-in for a glass surface: flat, opaque, no blur, no
/// shader. Same size and shape, so layouts don't move.
Widget _flatSurface(
  BuildContext context, {
  required Widget child,
  double? width,
  double? height,
  required double radius,
  EdgeInsetsGeometry padding = EdgeInsets.zero,
}) {
  final scheme = Theme.of(context).colorScheme;
  // Glass off (and not in Performance mode): the old see-through look, a 50%
  // tint with a hairline and no blur. Performance mode stays opaque.
  final seeThrough = !GlassPrefs.glass && !PerformancePrefs.enabled;
  final isLight = Theme.of(context).brightness == Brightness.light;
  return Container(
    width: width,
    height: height,
    padding: padding,
    decoration: BoxDecoration(
      color: seeThrough
          ? (isLight ? Colors.white : Colors.black).withValues(alpha: 0.5)
          : scheme.surfaceContainerHigh,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: scheme.onSurface.withValues(alpha: seeThrough ? 0.16 : 0.08),
      ),
    ),
    child: Material(type: MaterialType.transparency, child: child),
  );
}

/// Circular 44x44 Liquid Glass icon or widget button for floating top bars.
class FloatingGlassCircleButton extends StatelessWidget {
  const FloatingGlassCircleButton({
    super.key,
    this.buttonKey,
    this.icon,
    this.child,
    this.tooltip,
    this.onPressed,
    this.iconColor,
    this.iconSize = 20,
    this.size = 44,
    this.scrollProgress = 0.0,
  }) : assert(icon != null || child != null);

  final Key? buttonKey;
  final IconData? icon;
  final Widget? child;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? iconColor;
  final double iconSize;
  final double size;
  final double scrollProgress;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _glassListenable(),
    builder: (context, _) {
      final style = resolveFloatingGlassStyle(
        context,
        scrollProgress: scrollProgress,
      );
      final fg = iconColor ?? style.foreground;
      final effectiveFg = onPressed == null ? fg.withValues(alpha: 0.42) : fg;
      final content = child ?? Icon(icon, size: iconSize, color: effectiveFg);
      if (PerformancePrefs.enabled || !GlassPrefs.glass) {
        Widget flat = _flatSurface(
          context,
          width: size,
          height: size,
          radius: size / 2,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: Center(child: content),
          ),
        );
        if (tooltip != null && tooltip!.isNotEmpty) {
          flat = Tooltip(message: tooltip!, child: flat);
        }
        return Semantics(
          key: buttonKey,
          button: true,
          label: tooltip,
          child: flat,
        );
      }
      // GlassButton gives the dock's jelly press + drag stretch.
      Widget button = GlassButton.custom(
        key: buttonKey,
        useOwnLayer: !_SharedGlassLayer.of(context),
        width: size,
        height: size,
        quality: style.quality,
        settings: style.settings,
        shape: const LiquidOval(),
        enabled: onPressed != null,
        onTap: onPressed ?? () {},
        child: content,
      );
      if (tooltip != null && tooltip!.isNotEmpty) {
        button = Tooltip(message: tooltip!, child: button);
      }
      return Semantics(button: true, label: tooltip, child: button);
    },
  );
}

/// Action that adapts cleanly between a shared [FloatingGlassActionGroup] pill
/// and a standalone [FloatingGlassCircleButton].
class FloatingGlassClusterAction extends StatelessWidget {
  const FloatingGlassClusterAction({
    super.key,
    this.buttonKey,
    this.icon,
    this.child,
    this.tooltip,
    this.onPressed,
    this.iconColor,
    this.iconSize = 21,
    this.scrollProgress = 0.0,
  }) : assert(icon != null || child != null);

  final Key? buttonKey;
  final IconData? icon;
  final Widget? child;
  final String? tooltip;
  final VoidCallback? onPressed;
  final Color? iconColor;
  final double iconSize;
  final double scrollProgress;

  @override
  Widget build(BuildContext context) {
    final cluster = _GlassClusterScope.maybeOf(context);
    if (cluster == null) {
      return FloatingGlassCircleButton(
        buttonKey: buttonKey,
        icon: icon,
        tooltip: tooltip,
        onPressed: onPressed,
        iconColor: iconColor,
        iconSize: iconSize,
        scrollProgress: scrollProgress,
        child: child,
      );
    }
    return ListenableBuilder(
      listenable: _glassListenable(),
      builder: (context, _) {
        final style = resolveFloatingGlassStyle(
          context,
          scrollProgress: cluster.scrollProgress,
        );
        final fg = iconColor ?? style.foreground;
        final effectiveFg = onPressed == null ? fg.withValues(alpha: 0.42) : fg;
        final content = child ?? Icon(icon, size: iconSize, color: effectiveFg);
        Widget item = Material(
          key: buttonKey,
          type: MaterialType.transparency,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onPressed,
            child: SizedBox(
              width: 40,
              height: 42,
              child: Center(child: content),
            ),
          ),
        );
        if (tooltip != null && tooltip!.isNotEmpty) {
          item = Tooltip(message: tooltip!, child: item);
        }
        return Semantics(button: true, label: tooltip, child: item);
      },
    );
  }
}

/// Capsule container for one or more trailing actions (collapses to a clean
/// circle when holding a single action).
class FloatingGlassActionGroup extends StatelessWidget {
  const FloatingGlassActionGroup({
    super.key,
    required this.children,
    this.height = 44,
    this.scrollProgress = 0.0,
    this.padding = const EdgeInsets.symmetric(horizontal: 2),
  });

  final List<Widget> children;
  final double height;
  final double scrollProgress;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: _glassListenable(),
      builder: (context, _) {
        final style = resolveFloatingGlassStyle(
          context,
          scrollProgress: scrollProgress,
        );
        if (PerformancePrefs.enabled || !GlassPrefs.glass) {
          return _GlassClusterScope(
            scrollProgress: scrollProgress,
            child: _flatSurface(
              context,
              height: height,
              width: children.length == 1 ? height : null,
              radius: height / 2,
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          );
        }
        return _GlassClusterScope(
          scrollProgress: scrollProgress,
          child: GlassButton.custom(
            useOwnLayer: !_SharedGlassLayer.of(context),
            // One action: an exact circle, not a 44x44 capsule's near-oval.
            width: children.length == 1 ? height : null,
            height: height,
            quality: style.quality,
            settings: style.settings,
            shape: LiquidRoundedRectangle(borderRadius: height / 2),
            stretch: 0.3,
            onTap: () {},
            child: Material(
              type: MaterialType.transparency,
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ),
        );
      },
    );
  }
}

/// General Liquid Glass pill surface for floating headers and search inputs.
class FloatingGlassPill extends StatelessWidget {
  const FloatingGlassPill({
    super.key,
    required this.child,
    this.width,
    this.height = 44,
    this.borderRadius,
    this.padding = EdgeInsets.zero,
    this.scrollProgress = 0.0,
  });

  final Widget child;
  final double? width;
  final double? height;
  final double? borderRadius;
  final EdgeInsetsGeometry padding;
  final double scrollProgress;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _glassListenable(),
    builder: (context, _) {
      final style = resolveFloatingGlassStyle(
        context,
        scrollProgress: scrollProgress,
      );
      final radius = borderRadius ?? ((height ?? 44) / 2);
      if (PerformancePrefs.enabled || !GlassPrefs.glass) {
        return _flatSurface(
          context,
          width: width,
          height: height,
          radius: radius,
          padding: padding,
          child: child,
        );
      }
      return GlassContainer(
        useOwnLayer: !_SharedGlassLayer.of(context),
        width: width,
        height: height,
        padding: padding,
        quality: style.quality,
        settings: style.settings,
        shape: LiquidRoundedRectangle(borderRadius: radius),
        child: Material(type: MaterialType.transparency, child: child),
      );
    },
  );
}

/// Reusable mobile floating Liquid Glass top bar with optional back button,
/// centered/start title, and trailing glass actions.
class FloatingGlassHeaderBar extends StatelessWidget {
  const FloatingGlassHeaderBar({
    super.key,
    this.title,
    this.titleContent,
    this.leading,
    this.showBack = false,
    this.onBack,
    this.actions = const [],
    this.scrollProgress = 0.0,
    this.padding = const EdgeInsets.fromLTRB(16, 6, 16, 6),
  }) : assert(title == null || titleContent == null);

  final String? title;
  final Widget? titleContent;
  final Widget? leading;
  final bool showBack;
  final VoidCallback? onBack;
  final List<Widget> actions;
  final double scrollProgress;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final l = MaterialLocalizations.of(context);
    final hasTitle = title != null || titleContent != null;
    final leadingWidget =
        leading ??
        (showBack
            ? FloatingGlassCircleButton(
                icon: Icons.arrow_back_ios_new_rounded,
                iconSize: 19,
                tooltip: l.backButtonTooltip,
                scrollProgress: scrollProgress,
                onPressed: onBack ?? () => Navigator.of(context).maybePop(),
              )
            : null);

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: padding,
        child: FloatingGlassMotion(
          scrollProgress: scrollProgress,
          child: _SharedGlassLayer.wrap(
            scrollProgress: scrollProgress,
            child: Row(
              children: [
                ?leadingWidget,
                if (leadingWidget != null && hasTitle)
                  const SizedBox(width: 12),
                if (hasTitle)
                  Expanded(
                    child:
                        titleContent ??
                        Text(
                          title!,
                          style: AppText.barTitle.copyWith(
                            fontSize: 20,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.3,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  )
                else
                  const Spacer(),
                if (actions.isNotEmpty) ...[
                  if (hasTitle) const SizedBox(width: 12),
                  FloatingGlassActionGroup(
                    scrollProgress: scrollProgress,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Turns a plain [IconButton] into a glass cluster action (same jelly as the
/// back button); anything else is left as it is.
Widget floatingGlassAction(Widget action) {
  if (action is IconButton && action.icon is Icon) {
    final icon = action.icon as Icon;
    if (icon.icon != null) {
      return FloatingGlassClusterAction(
        key: action.key,
        icon: icon.icon,
        tooltip: action.tooltip,
        onPressed: action.onPressed,
        iconColor: icon.color ?? action.color,
        iconSize: icon.size ?? action.iconSize ?? 21,
      );
    }
  }
  return action;
}

/// Reuses a screen's toolbar contents in a safe-area glass header. Keeping
/// the toolbar in Scaffold's app-bar slot reserves space above the body,
/// including space for an existing tab bar.
PreferredSizeWidget floatingGlassPageAppBar(
  PreferredSizeWidget toolbar, {
  bool keepBottom = true,
}) {
  if (!useMobileGlassHeader || toolbar is! AppBar) return toolbar;
  return _FloatingGlassPageAppBar(toolbar, keepBottom: keepBottom);
}

class _FloatingGlassPageAppBar extends StatelessWidget
    implements PreferredSizeWidget {
  const _FloatingGlassPageAppBar(this.toolbar, {required this.keepBottom});

  final AppBar toolbar;
  final bool keepBottom;

  PreferredSizeWidget? get _bottom => keepBottom ? toolbar.bottom : null;

  @override
  Size get preferredSize =>
      Size.fromHeight(kToolbarHeight + (_bottom?.preferredSize.height ?? 0));

  @override
  Widget build(BuildContext context) {
    final title = toolbar.title;
    final leading = toolbar.leading;
    final showBack =
        toolbar.automaticallyImplyLeading &&
        (ModalRoute.of(context)?.impliesAppBarDismissal ?? false);
    final leadingButton = leading is IconButton
        ? FloatingGlassCircleButton(
            buttonKey: leading.key,
            icon: Icons.arrow_back_ios_new_rounded,
            tooltip:
                leading.tooltip ??
                MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: leading.onPressed,
          )
        : leading;

    final theme = Theme.of(context);
    final darkBackground =
        ThemeData.estimateBrightnessForColor(
          toolbar.backgroundColor ?? theme.scaffoldBackgroundColor,
        ) ==
        Brightness.dark;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          toolbar.systemOverlayStyle ??
          theme.appBarTheme.systemOverlayStyle ??
          (darkBackground
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FloatingGlassHeaderBar(
            showBack: showBack,
            leading: leadingButton,
            titleContent: switch (title) {
              TextField() => FloatingGlassPill(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: title,
              ),
              Text() => DefaultTextStyle.merge(
                style: AppText.barTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                child: title,
              ),
              _ => title,
            },
            actions: [
              for (final action in toolbar.actions ?? const <Widget>[])
                floatingGlassAction(action),
            ],
          ),
          ?_bottom,
        ],
      ),
    );
  }
}

/// Tracks scroll direction so a floating top bar can slide away on the way
/// down and come back on the way up. Feed it from a [NotificationListener].
class FloatingGlassScrollHide {
  final ValueNotifier<bool> hidden = ValueNotifier<bool>(false);

  /// Past this much scroll the bar may hide; near the top it always shows.
  static const _topZone = 56.0;

  void onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return;
    final mode = GlassPrefs.barMode;
    if (mode == BarMode.pinned) {
      hidden.value = false;
      return;
    }
    if (mode == BarMode.sticky) {
      // Gone as soon as you leave the top, back only when you return to it.
      hidden.value = n.metrics.pixels > _topZone;
      return;
    }
    final pixels = n.metrics.pixels;
    if (pixels <= _topZone) {
      hidden.value = false;
    } else if (n is ScrollUpdateNotification) {
      final d = n.scrollDelta ?? 0;
      if (d > 3) {
        hidden.value = true;
      } else if (d < -3) {
        hidden.value = false;
      }
    }
  }

  void dispose() => hidden.dispose();
}

/// Slides [child] up out of view while [hide] is true.
class FloatingGlassHideOnScroll extends StatelessWidget {
  const FloatingGlassHideOnScroll({
    super.key,
    required this.hide,
    required this.child,
  });

  final ValueListenable<bool> hide;
  final Widget child;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: hide,
    builder: (context, hidden, child) => AnimatedSlide(
      offset: hidden ? const Offset(0, -1.4) : Offset.zero,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: IgnorePointer(ignoring: hidden, child: child),
    ),
    child: child,
  );
}
