import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;

import '../../core/app_mode.dart';
import '../../core/di/injector.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/animation_prefs.dart';
import '../../core/ui/floating_glass_header.dart';
import '../../core/ui/settings_widgets.dart';
import '../../core/ui/settings_search_target.dart';
import 'settings_controls.dart';

bool get useMobileSettings =>
    !sl.isRegistered<AppMode>() || !sl<AppMode>().isTv;

bool settingsAnimationsEnabled(BuildContext context) =>
    AnimationPrefs.listAnimations && !MediaQuery.disableAnimationsOf(context);

const _largeToolbarHeight = 64.0;
const _expandedToolbarHeight = 116.0;

/// The mobile header shares the scroll position of the body, including
/// reorderable lists. TV callers keep their original scaffold.
class SettingsScaffold extends StatefulWidget {
  const SettingsScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.glassActions,
    this.topOverlay,
    this.showBack = true,
    this.onBack,
    this.backgroundColor,
    this.onScroll,
  });

  final String title;
  final Widget body;
  final List<Widget>? actions;
  final List<Widget>? glassActions;
  final Widget? topOverlay;
  final bool showBack;
  final VoidCallback? onBack;
  final Color? backgroundColor;
  final NotificationListenerCallback<ScrollNotification>? onScroll;

  @override
  State<SettingsScaffold> createState() => _SettingsScaffoldState();
}

class _SettingsScaffoldState extends State<SettingsScaffold> {
  final ValueNotifier<double> _scrollOffset = ValueNotifier<double>(0);

  @override
  void dispose() {
    _scrollOffset.dispose();
    super.dispose();
  }

  bool _handleScroll(ScrollNotification notification) {
    if (notification.depth == 0 && notification.metrics.axis == Axis.vertical) {
      final next = notification.metrics.pixels.clamp(0.0, 120.0);
      if (next != _scrollOffset.value) {
        _scrollOffset.value = next;
      }
    }
    return widget.onScroll?.call(notification) ?? false;
  }

  double _trailingReservedWidth() {
    final glassCount = widget.glassActions?.length ?? 0;
    if (glassCount > 0) return glassCount * 40.0 + 24.0;
    final actionCount = widget.actions?.length ?? 0;
    if (actionCount > 0) return actionCount == 1 ? 84.0 : 148.0;
    return 0;
  }

  @override
  Widget build(BuildContext context) {
    if (!useMobileSettings) {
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
    final searchActive = widget.topOverlay != null;
    final headerTheme = theme.copyWith(
      textTheme: theme.textTheme.copyWith(
        headlineMedium: AppText.largeTitle.copyWith(
          fontSize: 30,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.5,
          color: scheme.onSurface,
        ),
        titleLarge: AppText.title.copyWith(
          fontSize: 20,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.3,
          color: scheme.onSurface,
        ),
      ),
    );
    final trailingReserve = _trailingReservedWidth();
    final header = _SettingsHeaderSliver(
      scrollOffset: _scrollOffset,
      searchActive: searchActive,
      headerTheme: headerTheme,
      surface: scheme.surface,
      title: widget.title,
      leadingWidth: widget.showBack ? 68 : 16,
      trailingReserve: trailingReserve,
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
                top:
                    topInset +
                    (searchActive ? kToolbarHeight : _largeToolbarHeight),
                left: 0,
                right: 0,
                child: ValueListenableBuilder<double>(
                  valueListenable: _scrollOffset,
                  builder: (_, offset, _) => FloatingGlassTopScrim(
                    scrollProgress: searchActive
                        ? 1.0
                        : (offset / 48.0).clamp(0.0, 1.0),
                    height: 22,
                    featherOnly: true,
                    color: scheme.surface,
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: (widget.topOverlay == null
                        ? ValueListenableBuilder<double>(
                            valueListenable: _scrollOffset,
                            child: RepaintBoundary(
                              child: _SettingsFloatingControls(
                                showBack: widget.showBack,
                                onBack: widget.onBack,
                                actions: widget.actions,
                                glassActions: widget.glassActions,
                              ),
                            ),
                            builder: (_, offset, child) => FloatingGlassMotion(
                              scrollProgress: offset / 48.0,
                              child: child!,
                            ),
                          )
                        : RepaintBoundary(child: widget.topOverlay!)),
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

class _SettingsHeaderSliver extends StatelessWidget {
  const _SettingsHeaderSliver({
    required this.scrollOffset,
    required this.searchActive,
    required this.headerTheme,
    required this.surface,
    required this.title,
    required this.leadingWidth,
    required this.trailingReserve,
  });

  final ValueNotifier<double> scrollOffset;
  final bool searchActive;
  final ThemeData headerTheme;
  final Color surface;
  final String title;
  final double leadingWidth;
  final double trailingReserve;

  @override
  Widget build(BuildContext context) {
    // The flexible-space layer sits behind the collapsed title and above the
    // scrolling cards. Only its paint changes as the scroll offset updates.
    final topInset = MediaQuery.paddingOf(context).top;
    final background = Stack(
      fit: StackFit.expand,
      children: [
        Positioned(
          top: 0,
          left: 0,
          right: 0,
          height:
              topInset + (searchActive ? kToolbarHeight : _largeToolbarHeight),
          child: RepaintBoundary(
            child: ValueListenableBuilder<double>(
              valueListenable: scrollOffset,
              builder: (_, offset, _) => DecoratedBox(
                decoration: BoxDecoration(
                  color: surface.withValues(
                    alpha: searchActive
                        ? 0.94
                        : 0.94 * (offset / 48.0).clamp(0.0, 1.0),
                  ),
                ),
              ),
            ),
          ),
        ),
        if (!searchActive)
          Column(
            children: [
              SizedBox(height: topInset + _largeToolbarHeight),
              Expanded(
                child: ClipRect(
                  child: OverflowBox(
                    alignment: AlignmentDirectional.bottomStart,
                    minHeight: _expandedToolbarHeight - _largeToolbarHeight,
                    maxHeight: _expandedToolbarHeight - _largeToolbarHeight,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Align(
                        alignment: AlignmentDirectional.bottomStart,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: headerTheme.textTheme.headlineMedium,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
      ],
    );
    if (searchActive) {
      return SliverAppBar(
        automaticallyImplyLeading: false,
        pinned: true,
        toolbarHeight: kToolbarHeight,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: background,
      );
    }
    return Theme(
      data: headerTheme,
      child: SliverAppBar.large(
        automaticallyImplyLeading: false,
        leading: const SizedBox.shrink(),
        leadingWidth: leadingWidth,
        actions: trailingReserve > 0
            ? [SizedBox(width: trailingReserve)]
            : null,
        pinned: true,
        toolbarHeight: _largeToolbarHeight,
        expandedHeight: _expandedToolbarHeight,
        scrolledUnderElevation: 0,
        backgroundColor: Colors.transparent,
        foregroundColor: headerTheme.colorScheme.onSurface,
        surfaceTintColor: Colors.transparent,
        flexibleSpace: background,
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    );
  }
}

class _SettingsFloatingControls extends StatelessWidget {
  const _SettingsFloatingControls({
    required this.showBack,
    required this.onBack,
    required this.actions,
    required this.glassActions,
  });

  final bool showBack;
  final VoidCallback? onBack;
  final List<Widget>? actions;
  final List<Widget>? glassActions;

  @override
  Widget build(BuildContext context) {
    final backTooltip = MaterialLocalizations.of(context).backButtonTooltip;
    final hasGlassActions = glassActions != null && glassActions!.isNotEmpty;
    final hasRawActions = actions != null && actions!.isNotEmpty;
    if (!showBack && !hasGlassActions && !hasRawActions) {
      return const SizedBox.shrink();
    }
    return Row(
      children: [
        if (showBack)
          FloatingGlassCircleButton(
            icon: Icons.arrow_back_ios_new_rounded,
            iconSize: 19,
            tooltip: backTooltip,
            onPressed: onBack ?? () => Navigator.of(context).maybePop(),
          ),
        const Spacer(),
        if (hasGlassActions)
          FloatingGlassActionGroup(children: glassActions!)
        else if (hasRawActions)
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
