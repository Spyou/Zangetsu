import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import '../ui/performance_prefs.dart';
import 'app_colors.dart';
import 'app_text.dart';

/// Performance mode: screens just appear, no slide/zoom transition.
class _InstantTransitions extends PageTransitionsBuilder {
  const _InstantTransitions();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

ThemeData buildAppTheme() {
  final scheme = ColorScheme.dark(
    surface: AppColors.bg,
    primary: AppColors.textPrimary, // white primary actions
    secondary: AppColors.accent,
    onPrimary: Colors.black,
  );
  return ThemeData(
    useMaterial3: true,
    fontFamily: AppText.fontFamily,
    fontFamilyFallback: AppText.fontFamilyFallback,
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.bg,
    splashFactory: PerformancePrefs.enabled
        ? NoSplash.splashFactory
        : InkSparkle.splashFactory,
    pageTransitionsTheme: PerformancePrefs.enabled
        ? const PageTransitionsTheme(
            builders: {
              TargetPlatform.android: _InstantTransitions(),
              // Keep the native slide on iOS: it is what carries the
              // edge swipe-back, and it costs next to nothing to draw.
              TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
              TargetPlatform.fuchsia: _InstantTransitions(),
            },
          )
        : null,
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.hairline,
      thickness: 0.5,
      space: 0.5,
    ),
  );
}
