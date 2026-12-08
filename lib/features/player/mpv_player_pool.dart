import 'dart:async';

import 'engine/z_player.dart';
import 'engine/z_player_factory.dart';

/// Prepares one unused player. Played sessions are always disposed, never reused.
class MpvPlayerPool {
  MpvPlayerPool({ZPlayer Function(bool libass)? createPlayer})
    : _createPlayer = createPlayer ?? _newPlayer;

  final ZPlayer Function(bool libass) _createPlayer;
  ZPlayer? _warm;
  bool? _warmLibass;

  ZPlayer acquire({required bool libass}) {
    final warm = _warm;
    final matches = _warmLibass == libass;
    _warm = null;
    _warmLibass = null;
    if (warm != null) {
      if (matches) return warm;
      unawaited(_discard(warm));
    }
    return _createPlayer(libass);
  }

  void warmUp({required bool libass}) {
    if (_warm != null) return;
    try {
      _warm = _createPlayer(libass);
      _warmLibass = libass;
    } catch (_) {
      // Preparation is optional; acquire still creates a fresh player.
    }
  }

  Future<void> clear() async {
    final warm = _warm;
    _warm = null;
    _warmLibass = null;
    if (warm != null) await _discard(warm);
  }

  Future<void> _discard(ZPlayer player) async {
    try {
      await player.dispose();
    } catch (_) {
      // Failure to discard unused preparation must not interrupt navigation.
    }
  }

  static ZPlayer _newPlayer(bool libass) => createZPlayer(libass: libass);
}
