import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

/// One switch for slow phones: when on, the app drops glass blur, animations
/// and page transitions. Off by default for everyone, including low-end
/// phones. There are no per-item options on purpose.
///
/// Held in memory so any widget can read [enabled] for free; Hive is only
/// touched at init and when the user flips it.
class PerformancePrefs {
  static const String boxName = 'ui_prefs';
  static const String _key = 'performanceMode';

  static bool enabled = false;

  /// Bumped on change so the app theme and glass surfaces rebuild live.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static Future<Box> _open() async => Hive.isBoxOpen(boxName)
      ? Hive.box(boxName)
      : await openBoxSafely(boxName);

  static Future<void> init() async {
    enabled = (await _open()).get(_key, defaultValue: false) as bool;
  }

  static Future<void> setEnabled(bool value) async {
    enabled = value;
    revision.value++;
    await (await _open()).put(_key, value);
  }
}
