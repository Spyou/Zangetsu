import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

/// How the top bar behaves while a page scrolls.
enum BarMode {
  /// Slides away on scroll down, comes back on scroll up.
  floating,

  /// Always stays at the top.
  pinned,

  /// Scrolls away with the page and only comes back at the very top.
  sticky,
}

/// Look settings for the mobile top bars and buttons (the navbar has its own
/// settings and is not touched here).
///
/// [glass] on is Liquid glass; off is the old see-through look (a 50% tint,
/// no blur). [barMode] picks how the bar moves. Glass defaults off, the bar
/// defaults to floating.
///
/// Held in memory so any widget can read them for free; Hive is only touched
/// at init and when the user flips one.
class GlassPrefs {
  static const String boxName = 'ui_prefs';
  static const String _glassKey = 'glassBars';
  static const String _floatingKey = 'floatingBar'; // old on/off switch
  static const String _barKey = 'barMode';

  static bool glass = false;
  static BarMode barMode = BarMode.floating;

  /// Bumped on change so the app rebuilds live.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static Future<Box> _open() async => Hive.isBoxOpen(boxName)
      ? Hive.box(boxName)
      : await openBoxSafely(boxName);

  static Future<void> init() async {
    final box = await _open();
    glass = box.get(_glassKey, defaultValue: false) as bool;
    final saved = box.get(_barKey) as int?;
    if (saved != null && saved >= 0 && saved < BarMode.values.length) {
      barMode = BarMode.values[saved];
    } else if (box.get(_floatingKey, defaultValue: true) == false) {
      barMode = BarMode.pinned; // the old switch's Off meant "stay put"
    }
  }

  static Future<void> setGlass(bool value) async {
    glass = value;
    revision.value++;
    await (await _open()).put(_glassKey, value);
  }

  static Future<void> setBarMode(BarMode value) async {
    barMode = value;
    revision.value++;
    await (await _open()).put(_barKey, value.index);
  }
}
