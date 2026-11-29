import 'dart:io';

import 'package:flutter/services.dart';

import 'subscription_store.dart';

/// Mirrors CloudStream (`cs:`) subscriptions to the native side, which runs the
/// periodic background "new episode" worker (CloudStream's own design — a native
/// WorkManager job re-runs `PluginHost.load()`). JS sources can't run in that
/// native worker, so they're checked on app launch (Dart) instead.
/// Android-only; a no-op elsewhere.
class CsNotify {
  CsNotify._();

  static const MethodChannel _ch = MethodChannel('zangetsu/cloudstream');

  /// Push the current CS subscriptions to native (merged there so the worker's
  /// advanced counts survive) and (re)schedule / cancel the periodic worker.
  static Future<void> sync(List<Subscription> all) async {
    if (!Platform.isAndroid) return;
    final cs = all
        .where((s) => s.sourceId.startsWith('cs:'))
        .map(
          (s) => {
            'apiName': s.sourceId.substring(3),
            'url': s.url,
            'title': s.title,
            'lastCount': s.lastCount,
          },
        )
        .toList();
    try {
      await _ch.invokeMethod('syncSubscriptions', {'subs': cs});
    } catch (_) {}
  }

  /// The alerts the native worker raised since the app last looked, as JSON
  /// (`[{apiName, url, title, episode, at}]`), and clears that queue. Null off
  /// Android or when there is nothing.
  static Future<String?> takePendingAlerts() async {
    if (!Platform.isAndroid) return null;
    try {
      return await _ch.invokeMethod<String>('takePendingEpisodeAlerts');
    } catch (_) {
      return null;
    }
  }

  /// Run the CS background check once, now (warm host if the app is alive).
  static Future<void> checkNow() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('checkSubscriptionsNow');
    } catch (_) {}
  }
}
