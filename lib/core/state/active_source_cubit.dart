import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart' show isNuvioId;

/// Holds the id of the currently-active content source (e.g. 'allanime',
/// 'netmirror_pv') and **persists** it so the user's pick survives restarts.
///
/// The chosen id is written to a tiny Hive box on every change and read back at
/// construction. If the saved id is no longer valid (the provider was disabled
/// or uninstalled), it falls back to [fallback] so the app never boots pointing
/// at a source that isn't loaded.
class ActiveSourceCubit extends Cubit<String> {
  ActiveSourceCubit({
    Box? box,
    String fallback = 'allanime',
    Set<String>? valid,
  }) : _box = box,
       _fallback = fallback,
       super(_restore(box, fallback, valid)) {
    // A saved Mihon/Aniyomi pick isn't "valid" yet at boot because those
    // sources load a moment later. Keep it (no flash of the fallback) and wait;
    // reapplySaved confirms it, or we give up after a while.
    final saved = box?.get(_key) as String?;
    if (saved != null &&
        saved == state &&
        valid != null &&
        !valid.contains(saved)) {
      _pending = true;
      _giveUp = Timer(const Duration(seconds: 12), () {
        if (!_pending || isClosed) return;
        _pending = false;
        debugPrint('[active-source] "$saved" never loaded → fallback');
        emit(_fallback);
      });
    }
  }

  final String _fallback;
  bool _pending = false;

  /// True while a saved Mihon/Aniyomi/Stremio pick is still waiting for its source to
  /// load. Home holds its fetch until then, so nothing wrong flashes.
  bool get restoring => _pending;

  /// Called once the awaited source has loaded (Home reloads from here).
  void Function()? onRestored;
  Timer? _giveUp;

  static const _slowLoading = ['mihon:', 'ani:'];

  @override
  Future<void> close() {
    _giveUp?.cancel();
    return super.close();
  }

  static const String boxName = 'app_prefs';
  static const String _key = 'active_source';

  final Box? _box;

  /// Opens the prefs box. Call once during app bootstrap before constructing.
  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely(boxName);
    }
  }

  static String _restore(Box? box, String fallback, Set<String>? valid) {
    final saved = box?.get(_key) as String?;
    if (saved != null &&
        saved.isNotEmpty &&
        (valid == null ||
            valid.contains(saved) ||
            _slowLoading.any(saved.startsWith) ||
            saved == 'stremio' ||
            isNuvioId(saved))) {
      debugPrint(
        '[active-source] _restore · saved="$saved" → kept '
        '(valid=${valid?.length ?? "any"})',
      );
      return saved;
    }
    debugPrint(
      '[active-source] _restore · saved="$saved" → fallback="$fallback" '
      '(valid=${valid?.length ?? "any"} validSet=${valid?.take(5).toList()})',
    );
    return fallback;
  }

  void setSource(String id) {
    _pending = false; // the user picked something; stop waiting
    _giveUp?.cancel();
    if (id == state) return;
    emit(id);
    // Fire-and-forget; Hive serializes writes so ordering is preserved.
    _box?.put(_key, id);
  }

  /// Re-applies the persisted pick when it becomes valid *after* boot.
  ///
  /// Aniyomi sources load asynchronously, so a saved `ani:` source isn't in the
  /// valid set when [_restore] runs at construction — we fall back to a JS source
  /// then. Once the extensions register, the boot step calls this so the user's
  /// actual pick is honored instead of the fallback. Returns true if it changed.
  bool reapplySaved(bool Function(String id) isNowValid) {
    final saved = _box?.get(_key) as String?;
    if (_pending && saved == state && isNowValid(saved!)) {
      _pending = false;
      _giveUp?.cancel();
      debugPrint('[active-source] reapplySaved · "$saved" loaded');
      onRestored?.call();
      return true; // state is already right
    }
    if (saved == null || saved.isEmpty || saved == state) {
      debugPrint(
        '[active-source] reapplySaved · skip '
        '(saved="$saved" current="${state}" same=${saved == state})',
      );
      return false;
    }
    if (!isNowValid(saved)) {
      debugPrint('[active-source] reapplySaved · "$saved" not yet valid');
      return false;
    }
    debugPrint('[active-source] reapplySaved · "$saved" → applied');
    emit(saved);
    return true;
  }
}
