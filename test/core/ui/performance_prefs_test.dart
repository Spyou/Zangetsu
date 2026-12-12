import 'package:flutter/cupertino.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/theme/app_theme.dart';
import 'package:watch_app/core/ui/animation_prefs.dart';
import 'package:watch_app/core/ui/performance_prefs.dart';

void main() {
  tearDown(() => PerformancePrefs.enabled = false);

  test('performance mode is off by default', () {
    expect(PerformancePrefs.enabled, isFalse);
    expect(AnimationPrefs.listAnimations, isTrue);
  });

  test(
    'performance mode turns list animations off without losing the pref',
    () {
      PerformancePrefs.enabled = true;
      expect(AnimationPrefs.listAnimations, isFalse);
      PerformancePrefs.enabled = false;
      expect(AnimationPrefs.listAnimations, isTrue);
    },
  );

  test('performance mode keeps the iOS swipe-back transition', () {
    PerformancePrefs.enabled = true;
    final builders = buildAppTheme().pageTransitionsTheme.builders;
    expect(
      builders[TargetPlatform.iOS],
      isA<CupertinoPageTransitionsBuilder>(),
    );
  });
}
