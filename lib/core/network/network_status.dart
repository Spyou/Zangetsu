import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Whether the phone can really reach the internet: `true` online, `false`
/// offline, `null` not checked yet.
///
/// Asks a host we don't control instead of trusting the OS, because wifi with
/// no route out, a captive portal and a DNS block all report "connected".
/// Probed at launch and after the app returns to the foreground. Not polled.
class NetworkStatus {
  NetworkStatus._();

  static final ValueNotifier<bool?> online = ValueNotifier<bool?>(null);

  /// Swappable so tests need no real network.
  @visibleForTesting
  static Future<bool> Function() probe = _probe;
  @visibleForTesting
  static Duration confirmDelay = const Duration(seconds: 2);

  static bool _running = false;
  static bool _again = false;

  /// Re-checks now. A drop after being online is confirmed once more before it
  /// is believed, so a one-second blip on resume doesn't flash "offline".
  static Future<void> refresh() async {
    // A check is already running (up to ~9 s on a dead network): run one more
    // when it ends, so a resume during it never reads a stale answer.
    if (_running) {
      _again = true;
      return;
    }
    _running = true;
    try {
      do {
        _again = false;
        var ok = await probe();
        if (!ok && online.value == true) {
          await Future<void>.delayed(confirmDelay);
          ok = await probe();
        }
        online.value = ok;
      } while (_again);
    } finally {
      _running = false;
    }
  }
}

const _timeout = Duration(milliseconds: 4500);

Future<bool> _probe() async =>
    await _reach('https://www.gstatic.com/generate_204') ||
    await _reach('https://cloudflare.com/cdn-cgi/trace');

// Any HTTP reply means a route out. Demanding an exact status would call a
// VPN's 403 or a filtering DNS's rewritten reply "offline" and show a false
// "No internet" while everything works.
Future<bool> _reach(String url) async {
  final client = HttpClient()..connectionTimeout = _timeout;
  try {
    final req = await client.getUrl(Uri.parse(url)).timeout(_timeout);
    final res = await req.close().timeout(_timeout);
    await res.drain<void>();
    return true;
  } on Object {
    return false;
  } finally {
    client.close(force: true);
  }
}
