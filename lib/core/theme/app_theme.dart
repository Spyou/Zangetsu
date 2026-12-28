import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import '../app_mode.dart';
import '../di/injector.dart';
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

/// TV only: a white outline on the focused button. The stock focus tint is too
/// faint to see from the sofa, most of all on filled buttons.
ButtonStyle? _tvFocusOutline() {
  if (!sl.isRegistered<AppMode>() || !sl<AppMode>().isTv) return null;
  return ButtonStyle(
    side: WidgetStateProperty.resolveWith(
      (states) => states.contains(WidgetState.focused)
          ? const BorderSide(color: Colors.white, width: 2.5)
          : null,
    ),
  );
}

ThemeData buildAppTheme() {
  final tvFocus = _tvFocusOutline();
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
    filledButtonTheme: tvFocus == null
        ? null
        : FilledButtonThemeData(style: tvFocus),
    elevatedButtonTheme: tvFocus == null
        ? null
        : ElevatedButtonThemeData(style: tvFocus),
    outlinedButtonTheme: tvFocus == null
        ? null
        : OutlinedButtonThemeData(style: tvFocus),
    textButtonTheme: tvFocus == null
        ? null
        : TextButtonThemeData(style: tvFocus),
    dividerTheme: const DividerThemeData(
      color: AppColors.hairline,
      thickness: 0.5,
      space: 0.5,
    ),
  );
}
