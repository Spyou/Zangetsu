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
    final kb = memTotalKb;
    return kb != null && kb < 2 * 1024 * 1024;
  }

  /// Phones jank on blurred glass well above the TV cut-off, so they get a
  /// higher bar: under 4 GB of RAM.
  static bool get isLowEndPhone {
    final kb = memTotalKb;
    return kb != null && kb < 4 * 1024 * 1024;
  }

  static int? _kb;
  static bool _kbRead = false;

  /// MemTotal in kB on Android, null anywhere else or when unreadable.
  static int? get memTotalKb {
    if (_kbRead) return _kb;
    _kbRead = true;
    if (!Platform.isAndroid) return null;
    try {
      final line = File(
        '/proc/meminfo',
      ).readAsLinesSync().firstWhere((l) => l.startsWith('MemTotal:'));
      return _kb = int.parse(RegExp(r'\d+').firstMatch(line)!.group(0)!);
    } catch (_) {
      return null;
    }
  }
}
