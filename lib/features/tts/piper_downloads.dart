import 'package:flutter/foundation.dart';

import 'piper_store.dart';

typedef PiperDownload = ({double progress, bool unpacking});

const _store = PiperStore();
const _engineMb = 10;

/// Voice downloads live here, not in the sheet, so closing the sheet doesn't
/// cancel one and reopening it shows where it got to.
class PiperDownloads extends ChangeNotifier {
  PiperDownloads._();
  static final instance = PiperDownloads._();

  final _active = <String, PiperDownload>{};

  bool get busy => _active.isNotEmpty;
  PiperDownload? of(PiperVoice v) => _active[v.id];

  void _set(PiperVoice v, double progress, {bool unpacking = false}) {
    _active[v.id] = (progress: progress.clamp(0, 1), unpacking: unpacking);
    notifyListeners();
  }

  /// Engine first (Android, first time only), then the voice, as one bar.
  /// Returns false if it failed; nothing half-installed is left behind.
  Future<bool> download(PiperVoice v) async {
    if (busy) return false;
    final engineMb = await _store.engineReady() ? 0 : _engineMb;
    final total = engineMb + v.megabytes;
    _set(v, 0);
    try {
      await _store.installEngine(
        onProgress: (p) => _set(v, p * engineMb / total),
        onUnpack: () => _set(v, engineMb / total, unpacking: true),
      );
      await _store.installVoice(
        v,
        onProgress: (p) => _set(v, (engineMb + p * v.megabytes) / total),
        onUnpack: () => _set(v, 1, unpacking: true),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      _active.remove(v.id);
      notifyListeners();
    }
  }
}
