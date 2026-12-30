import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/theme/app_text.dart';
import '../../core/tv/tv_settings_panel.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import 'settings_controls.dart';

bool get useMobileSettings =>
    !sl.isRegistered<AppMode>() || !sl<AppMode>().isTv;

/// Follows system reduce-motion and Performance mode only. The "Animate lists"
/// switch is for list reveals and must not turn Settings transitions off.
bool settingsAnimationsEnabled(BuildContext context) =>
    !MediaQuery.disableAnimationsOf(context);

/// Height of the solid app bar below the status bar.
const _barHeight = 60.0;

/// The mobile header shares the scroll position of the body, including
/// reorderable lists. TV callers keep their original scaffold.
class SettingsScaffold extends StatefulWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.floatingActions,
    this.topOverlay,
    this.overlayExiting = false,
    this.showBack = true,
    this.onBack,
    this.backgroundColor,
    this.onScroll,
  });

  final String title;
  final Widget body;
  final List<Widget>? actions;
  final Widget? floatingActions;
  final Widget? topOverlay;

  /// The overlay is still on screen only to play its closing animation.
  final bool overlayExiting;
  final bool showBack;
  final VoidCallback? onBack;
  final Color? backgroundColor;
  final NotificationListenerCallback<ScrollNotification>? onScroll;

  @override
  State<SettingsScaffold> createState() => _SettingsScaffoldState();
}

class _SettingsScaffoldState extends State<SettingsScaffold> {
  // Drives the header fade, same as Home: clear at the top, softly covered
  // once the list scrolls under it.
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);
  final FloatingGlassScrollHide _hide = FloatingGlassScrollHide();

  @override
  void dispose() {
    _scrollOffset.dispose();
    _hide.dispose();
    super.dispose();
  }

  bool _handleScroll(ScrollNotification notification) {
    // While the search bar is open it stays put.
    if (widget.topOverlay == null) _hide.onScroll(notification);
    if (notification is ScrollUpdateNotification &&
        notification.metrics.axis == Axis.vertical) {
      final next = notification.metrics.pixels.clamp(0.0, 120.0);
      if (next != _scrollOffset.value) _scrollOffset.value = next;
    }
    return widget.onScroll?.call(notification) ?? false;
  }

  @override
  Widget build(BuildContext context) {
    if (!useMobileSettings) {
      if (TvSettingsPanel.maybeOf(context) != null) {
        return TvSettingsPanelPage(title: widget.title, body: widget.body);
      }
      return Scaffold(
        backgroundColor: widget.backgroundColor,
        appBar: settingsAppBar(
          widget.title,
          actions: widget.actions,
          showBack: widget.showBack,
          onBack: widget.onBack,
        ),
        body: widget.body,
      );
    }

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final topInset = MediaQuery.paddingOf(context).top;
    // Room for the solid bar; the page title lives inside the bar itself.
    final header = SliverToBoxAdapter(
      child: SizedBox(height: topInset + _barHeight),
    );

    return SettingsPresentation(
      child: SettingsControls(
        child: Scaffold(
          backgroundColor: scheme.surface,
          body: Stack(
            children: [
              NotificationListener<ScrollNotification>(
                onNotification: _handleScroll,
                child: RepaintBoundary(
                  child: Builder(
                    builder: (context) {
                      final list = widget.body;
                      const cacheExtent = ScrollCacheExtent.pixels(600);
                      return list is SettingsSearchList &&
                              list.scrollDirection == Axis.vertical
                          ? CustomScrollView(
                              key: list.key,
                              scrollCacheExtent: cacheExtent,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              slivers: [header, list.asSliver(context)],
                            )
                          : NestedScrollView(
                              headerSliverBuilder: (_, _) => [header],
                              body: Align(
                                alignment: Alignment.topCenter,
                                child: ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 720,
                                  ),
                                  child: widget.body,
                                ),
                              ),
                            );
                    },
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                // Like Home: the list scrolls under a soft fade, not a block,
                // and the whole bar slides away on scroll down.
                child: FloatingGlassHideOnScroll(
                  hide: _hide.hidden,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Positioned(
                        left: 0,
                        right: 0,
                        top: 0,
                        bottom: -22,
                        child: ValueListenableBuilder<double>(
                          valueListenable: _scrollOffset,
                          builder: (context, offset, _) {
                            final p = (offset / 48.0).clamp(0.0, 1.0);
                            // Strong behind the title and buttons, then a soft
                            // edge, so rows slide under instead of colliding.
                            return IgnorePointer(
                              child: DecoratedBox(
                                decoration: BoxDecoration(
                                  gradient: LinearGradient(
                                    begin: Alignment.topCenter,
                                    end: Alignment.bottomCenter,
                                    colors: [
                                      scheme.surface.withValues(
                                        alpha: 0.97 * p,
                                      ),
                                      scheme.surface.withValues(alpha: 0.9 * p),
                                      scheme.surface.withValues(alpha: 0),
                                    ],
                                    stops: const [0, 0.72, 1],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      SafeArea(
                        bottom: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                          // Keyed so the search pill keeps its state while it
                          // slides out (otherwise it would be rebuilt already shut).
                          child: Stack(
                            children: [
                              if (widget.topOverlay == null ||
                                  widget.overlayExiting)
                                KeyedSubtree(
                                  key: const ValueKey(
                                    'settings-header-controls',
                                  ),
                                  child: RepaintBoundary(
                                    child: _SettingsFloatingControls(
                                      title: widget.title,
                                      titleFadeIn: widget.overlayExiting,
                                      showBack: widget.showBack,
                                      onBack: widget.onBack,
                                      actions: widget.actions,
                                      floatingActions: widget.floatingActions,
                                    ),
                                  ),
                                ),
                              if (widget.topOverlay != null)
                                KeyedSubtree(
                                  key: const ValueKey(
                                    'settings-header-overlay',
                                  ),
                                  child: RepaintBoundary(
                                    child: widget.topOverlay!,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SettingsFloatingControls extends StatelessWidget {
  const _SettingsFloatingControls({
    required this.title,
    required this.titleFadeIn,
    required this.showBack,
    required this.onBack,
    required this.actions,
    required this.floatingActions,
  });

  final String title;

  /// Fade the title in (used when search has just closed over it).
  final bool titleFadeIn;
  final bool showBack;
  final VoidCallback? onBack;
  final List<Widget>? actions;
  final Widget? floatingActions;

  @override
  Widget build(BuildContext context) {
    final backTooltip = MaterialLocalizations.of(context).backButtonTooltip;
    final hasRawActions = actions != null && actions!.isNotEmpty;
    return Row(
      children: [
        if (showBack)
          FloatingGlassCircleButton(
            icon: Icons.arrow_back_ios_new_rounded,
            iconSize: 19,
            tooltip: backTooltip,
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          ),
        Expanded(
          child: Padding(
            padding: EdgeInsetsDirectional.only(start: showBack ? 14 : 4),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: titleFadeIn ? 0 : 1, end: 1),
              duration: const Duration(milliseconds: 220),
              builder: (context, t, child) => Opacity(opacity: t, child: child),
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppText.largeTitle.copyWith(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.4,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
          ),
        ),
        if (floatingActions != null)
          floatingActions!
        else if (hasRawActions && actions!.every((a) => a is IconButton))
          FloatingGlassActionGroup(
            children: [for (final a in actions!) floatingGlassAction(a)],
          )
        else if (hasRawActions)
          // Text buttons etc. don't fit the fixed-size jelly group.
          FloatingGlassPill(
            height: 48,
            borderRadius: 24,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: actions!),
          ),
      ],
    );
  }
}
