import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import '../../core/di/injector.dart';
import '../../core/theme/app_text.dart';
import '../../core/ui/liquid_nav_glass.dart';
import '../../core/ui/nav_prefs.dart';
import '../../core/ui/performance_prefs.dart';
import '../../core/ui/settings_widgets.dart';
import '../../l10n/l10n.dart';
import 'settings_scaffold.dart';

class SettingsSearchScroll extends ChangeNotifier {
  static const collapseDistance = 24.0;
  static const expandDistance = 16.0;

  bool _collapsed = false;
  bool get collapsed => _collapsed;
  double _distance = 0;
  ScrollDirection _direction = ScrollDirection.idle;

  void update(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return;
    if (notification is UserScrollNotification) {
      _direction = notification.direction;
      if (_direction == ScrollDirection.idle) _distance = 0;
      return;
    }
    if (notification is! ScrollUpdateNotification) return;
    if (notification.metrics.extentBefore < collapseDistance) {
      _distance = 0;
      _setCollapsed(false);
      return;
    }
    if (notification.metrics.pixels > notification.metrics.maxScrollExtent) {
      return;
    }
    final delta = notification.scrollDelta ?? 0;
    if (delta == 0 ||
        (notification.dragDetails == null &&
            _direction == ScrollDirection.idle)) {
      return;
    }
    if (_distance.sign != delta.sign) _distance = 0;
    _distance += delta;
    if (!_collapsed && _distance >= collapseDistance) {
      _setCollapsed(true);
    } else if (_collapsed && _distance <= -expandDistance) {
      _setCollapsed(false);
    }
  }

  void expand() => _setCollapsed(false);

  void _setCollapsed(bool value) {
    if (_collapsed == value) return;
    _collapsed = value;
    _distance = 0;
    notifyListeners();
  }
}

class SettingsSearchBar extends StatelessWidget {
  const SettingsSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.scroll,
    required this.onChanged,
    required this.onClear,
  });

  static const double space = 88;
  static const double _height = 54;
  final TextEditingController controller;
  final FocusNode focusNode;
  final SettingsSearchScroll scroll;
  final ValueChanged<String> onChanged;
  final VoidCallback onClear;

  void _expandAndFocus(BuildContext context) {
    scroll.expand();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted) focusNode.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final direction = Directionality.of(context);
    final scheme = Theme.of(context).colorScheme;
    final isLight = SettingsPresentation.isLight(context);
    final cardSurface = SettingsPresentation.cardColor(context);
    final accent = SettingsPresentation.accent(context, cardSurface);
    final navPrefs = sl.isRegistered<NavPrefs>() ? sl<NavPrefs>() : null;

    return SafeArea(
      top: false,
      minimum: const EdgeInsets.only(bottom: 12),
      child: Align(
        alignment: AlignmentDirectional.bottomEnd,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListenableBuilder(
            listenable: Listenable.merge([
              scroll,
              focusNode,
              controller,
              ?navPrefs,
              PerformancePrefs.revision,
            ]),
            builder: (context, _) {
              final glassTint =
                  navPrefs?.glassTint ?? NavPrefs.defaultGlassTint;
              final glassVisibility = navPrefs?.glassVisibility ?? 0.0;
              final glassQuality =
                  navPrefs?.glassQuality ?? NavPrefs.defaultGlassQuality;
              final glassBlurEnabled = navPrefs?.glassBlurEnabled ?? true;
              final baseGlass = liquidNavGlassSettings(
                glassTint,
                extraBlur: glassBlurEnabled,
                glassVisibility: glassVisibility,
              );
              final tintedGlassColor = isLight
                  ? Color.lerp(
                      scheme.surfaceContainerLowest.withValues(alpha: 0.64),
                      baseGlass.glassColor,
                      (glassVisibility * 0.45).clamp(0.0, 0.45),
                    )!
                  : Color.alphaBlend(
                      accent.withValues(alpha: 0.08),
                      baseGlass.glassColor,
                    );
              final glass = baseGlass.copyWith(glassColor: tintedGlassColor);

              final compact =
                  scroll.collapsed &&
                  !focusNode.hasFocus &&
                  controller.text.isEmpty;
              final duration = settingsAnimationsEnabled(context)
                  ? const Duration(milliseconds: 220)
                  : Duration.zero;
              // One glass surface for both states, so the shape never pops:
              // only its width animates (a 54px superellipse is a circle).
              // The field stays mounted at full width and is clipped, so a tap
              // can focus it straight away instead of waiting for it to grow.
              return LayoutBuilder(
                builder: (context, constraints) {
                  final fullWidth = constraints.maxWidth;
                  return AnimatedContainer(
                    duration: duration,
                    curve: Curves.easeOutCubic,
                    width: compact ? _height : fullWidth,
                    height: _height,
                    child: PerformancePrefs.enabled
                        ? Container(
                            height: _height,
                            decoration: BoxDecoration(
                              color: scheme.surfaceContainerHigh,
                              borderRadius: BorderRadius.circular(_height / 2),
                              border: Border.all(
                                color: scheme.onSurface.withValues(alpha: 0.08),
                              ),
                            ),
                            child: Material(
                              type: MaterialType.transparency,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  IgnorePointer(
                                    ignoring: compact,
                                    child: AnimatedOpacity(
                                      duration: duration,
                                      opacity: compact ? 0 : 1,
                                      child: OverflowBox(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        minWidth: 0,
                                        maxWidth: fullWidth,
                                        child: SizedBox(
                                          width: fullWidth,
                                          height: _height,
                                          child: _buildSearchField(
                                            l10n,
                                            direction,
                                            scheme,
                                            accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (compact)
                                    Semantics(
                                      button: true,
                                      label: l10n.settingsSearchHint,
                                      child: InkWell(
                                        key: const ValueKey(
                                          'settings-search-expand',
                                        ),
                                        customBorder: const CircleBorder(),
                                        onTap: () => _expandAndFocus(context),
                                        child: SizedBox(
                                          width: _height,
                                          height: _height,
                                          child: Icon(
                                            Icons.search_rounded,
                                            size: 22,
                                            color: accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          )
                        : GlassContainer(
                            useOwnLayer: true,
                            quality: glassQuality,
                            settings: glass,
                            height: _height,
                            padding: EdgeInsets.zero,
                            shape: const LiquidRoundedSuperellipse(
                              borderRadius: _height / 2,
                            ),
                            child: Material(
                              type: MaterialType.transparency,
                              child: Stack(
                                alignment: Alignment.center,
                                children: [
                                  IgnorePointer(
                                    ignoring: compact,
                                    child: AnimatedOpacity(
                                      duration: duration,
                                      opacity: compact ? 0 : 1,
                                      child: OverflowBox(
                                        alignment:
                                            AlignmentDirectional.centerStart,
                                        minWidth: 0,
                                        maxWidth: fullWidth,
                                        child: SizedBox(
                                          width: fullWidth,
                                          height: _height,
                                          child: _buildSearchField(
                                            l10n,
                                            direction,
                                            scheme,
                                            accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  if (compact)
                                    Semantics(
                                      button: true,
                                      label: l10n.settingsSearchHint,
                                      child: InkWell(
                                        key: const ValueKey(
                                          'settings-search-expand',
                                        ),
                                        customBorder: const CircleBorder(),
                                        onTap: () => _expandAndFocus(context),
                                        child: SizedBox(
                                          width: _height,
                                          height: _height,
                                          child: Icon(
                                            Icons.search_rounded,
                                            size: 22,
                                            color: accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildSearchField(
    AppLocalizations l10n,
    TextDirection direction,
    ColorScheme scheme,
    Color accent,
  ) => LayoutBuilder(
    builder: (context, inner) {
      if (inner.maxWidth < 120) {
        return Center(
          child: Icon(Icons.search_rounded, size: 22, color: accent),
        );
      }
      return Row(
        textDirection: direction,
        children: [
          const SizedBox(width: 18),
          Icon(Icons.search_rounded, size: 22, color: accent),
          Expanded(
            child: TextField(
              key: const ValueKey('settings-search-field'),
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              onSubmitted: (_) => focusNode.unfocus(),
              textInputAction: TextInputAction.search,
              cursorColor: accent,
              style: AppText.body.copyWith(
                fontSize: 15.5,
                color: scheme.onSurface,
              ),
              decoration: InputDecoration(
                hintText: l10n.settingsSearchHint,
                hintStyle: AppText.body.copyWith(
                  fontSize: 15.5,
                  fontWeight: FontWeight.w400,
                  color: scheme.onSurface.withValues(alpha: 0.72),
                ),
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 14,
                ),
                border: InputBorder.none,
              ),
            ),
          ),
          if (controller.text.isNotEmpty)
            IconButton(
              tooltip: l10n.clear,
              onPressed: onClear,
              icon: Icon(
                Icons.close_rounded,
                size: 20,
                color: scheme.onSurface.withValues(alpha: 0.68),
              ),
            ),
        ],
      );
    },
  );
}
