import 'dart:async';
import 'dart:io';

import 'package:firebase_in_app_messaging/firebase_in_app_messaging.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../app_mode.dart';
import '../di/injector.dart';
import '../logging/app_logger.dart';
import '../platform/apple_tv.dart';

/// Firebase campaigns configured for [event] can display once Home is visible.
class HomeInAppMessaging extends StatefulWidget {
  const HomeInAppMessaging({
    super.key,
    required this.selected,
    required this.child,
    this.setHomeVisible = _setHomeVisible,
  });

  static const event = 'home_ready';

  static Future<void> suppressAtStartup() => _setHomeVisible(false);

  static const _androidDisplay = MethodChannel('zangetsu/firebase_campaigns');

  static Future<void> _setHomeVisible(bool visible) async {
    // Phones and tablets only: no Android TV, no Apple TV.
    if (!(Platform.isAndroid || Platform.isIOS) || isAppleTv) return;
    if (sl.isRegistered<AppMode>() && sl<AppMode>().isTv) return;
    try {
      final messaging = FirebaseInAppMessaging.instance;
      if (Platform.isAndroid) {
        await _androidDisplay.invokeMethod<void>('setHomeVisible', visible);
      } else {
        await messaging.setMessagesSuppressed(!visible);
      }
      if (visible) await messaging.triggerEvent(event);
    } catch (error) {
      AppLogger.instance.log('[in-app-messaging] $error');
    }
  }

  final bool selected;
  final Widget child;
  final Future<void> Function(bool) setHomeVisible;

  @override
  State<HomeInAppMessaging> createState() => _HomeInAppMessagingState();
}

class _HomeInAppMessagingState extends State<HomeInAppMessaging>
    with WidgetsBindingObserver {
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final current = ModalRoute.isCurrentOf(context) ?? false;
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    // Android dialogs take window focus, which makes Flutter inactive even
    // while the activity and Home are still visible.
    final visible =
        widget.selected &&
        current &&
        (lifecycle == AppLifecycleState.resumed ||
            (_visible && lifecycle == AppLifecycleState.inactive));
    if (visible != _visible) {
      _visible = visible;
      if (visible) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _visible &&
              ModalRoute.of(context)?.isCurrent == true) {
            unawaited(widget.setHomeVisible(true));
          }
        });
      } else {
        unawaited(widget.setHomeVisible(false));
      }
    }
    return widget.child;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_visible) unawaited(widget.setHomeVisible(false));
    super.dispose();
  }
}
