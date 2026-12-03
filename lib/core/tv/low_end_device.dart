import 'dart:io';

/// Whether this device is a low-end box (under 2 GB of RAM), where the
/// heavier screen effects (full-page blurs) cost more frames than they are
/// worth. Those TVs also tend to have the weakest graphics chips, so RAM is
/// used as the cheap, synchronous sign of both.
class LowEndDevice {
  LowEndDevice._();

  static bool? _cached;

  /// True on Android devices with less than 2 GB of RAM. Read once from
  /// /proc/meminfo; false anywhere else or when it cannot be read.
  static bool get isLowEnd => _cached ??= _read();

  static bool _read() {
    if (!Platform.isAndroid) return false;
    try {
      final line = File(
        '/proc/meminfo',
      ).readAsLinesSync().firstWhere((l) => l.startsWith('MemTotal:'));
      final kb = int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!);
      return kb < 2 * 1024 * 1024;
    } catch (_) {
      return false;
    }
  }
}
