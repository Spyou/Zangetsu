import 'package:flutter/services.dart';

/// Android TV's "Fix screen flickering" setting: draws the app with Skia
/// instead of Impeller. Native owns the value because it is needed before
/// Flutter starts (see FlickerFix.kt), so a change only applies on restart.
class FlickerFix {
  const FlickerFix._();

  static const _device = MethodChannel('com.spyou.watch_app/device');

  /// The saved choice, and whether this run is really using it.
  static Future<({bool enabled, bool active})> read() async {
    try {
      final m = await _device.invokeMapMethod<String, bool>('flickerFix');
      return (enabled: m?['enabled'] ?? false, active: m?['active'] ?? false);
    } catch (_) {
      return (enabled: false, active: false);
    }
  }

  /// Saves the choice and reopens the app.
  static Future<void> setAndRestart(bool enabled) =>
      _device.invokeMethod('setFlickerFix', {'enabled': enabled});
}
