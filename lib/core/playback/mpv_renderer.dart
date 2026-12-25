import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';

import '../di/injector.dart';
import '../logging/app_logger.dart';
import 'playback_prefs.dart';

/// Which mpv video renderer to draw with: `gpu-next` (best picture, heavy) or
/// `gpu` (OpenGL, light). Pure so every case can be tested.
///
/// Only Android ever gets `gpu`; everything else keeps `gpu-next`. An explicit
/// choice in Settings wins. On Auto, weak phones draw with `gpu`, unless
/// Anime4K is on (its shaders need `gpu-next` and the user asked for them).
String pickMpvRenderer({
  required String choice,
  required String shaderStyle,
  required bool isAndroid,
  required bool weakDevice,
}) {
  if (!isAndroid) return 'gpu-next';
  if (choice == 'gpu') return 'gpu';
  if (choice == 'gpu-next') return 'gpu-next';
  if (shaderStyle != 'off') return 'gpu-next';
  return weakDevice ? 'gpu' : 'gpu-next';
}

/// A phone too weak for `gpu-next`: Android's own low-RAM flag, about 4 GB of
/// RAM or less, or a MediaTek Helio P/G chip (mt67xx), whose small Mali GPU
/// is what struggles with it.
bool isWeakForGpuNext({
  required bool lowRamFlag,
  required int ramMb,
  required String hardware,
}) {
  if (lowRamFlag) return true;
  if (ramMb > 0 && ramMb <= 4300) return true;
  return hardware.toLowerCase().startsWith('mt67');
}

bool? _weak;

/// The renderer for a new mpv player. Reads the Settings choice and, on Auto,
/// the device once (then remembers it). Logs the pick so a bug report shows it.
Future<String> mpvRenderer() async {
  final prefs = sl<PlaybackPrefs>();
  var info = '';
  if (Platform.isAndroid && _weak == null) {
    try {
      final d = await DeviceInfoPlugin().androidInfo;
      _weak = isWeakForGpuNext(
        lowRamFlag: d.isLowRamDevice,
        ramMb: d.physicalRamSize,
        hardware: d.hardware,
      );
      info =
          ' ram=${d.physicalRamSize}MB lowRam=${d.isLowRamDevice} hw=${d.hardware}';
    } catch (_) {
      // No answer: keep the picture-first renderer rather than guess weak.
      _weak = false;
    }
  }
  final vo = pickMpvRenderer(
    choice: prefs.videoOutput,
    shaderStyle: prefs.anime4kOn ? 'on' : 'off',
    isAndroid: Platform.isAndroid,
    weakDevice: _weak ?? false,
  );
  AppLogger.instance.log(
    '[mpv] renderer=$vo (setting=${prefs.videoOutput} weak=${_weak ?? false}$info)',
  );
  return vo;
}
