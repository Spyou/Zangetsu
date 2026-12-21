import 'dart:async';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';

import '../../features/auth/auth_cubit.dart';
import '../../features/comments/comment_notifications.dart';
import '../../features/comments/open_comment_thread.dart';
import '../announce/announcement.dart';
import '../di/injector.dart';
import 'notification_service.dart';

/// Firebase Cloud Messaging — broadcast a custom notification to every user for
/// free (FCM is $0 on all Firebase plans, unmetered).
///
/// Every device subscribes to the `all` topic; to reach everyone, send a
/// notification to the topic `all` from Firebase Console → Messaging. No server
/// or per-device token bookkeeping needed.
///
/// Delivery:
///   • Background / killed — the system shows the notification (image included).
///   • Foreground — FCM stays silent, so we redraw it via [NotificationService].
///
/// Every message we can see (foreground, or one the user tapped to open the app)
/// is also recorded into the [AnnouncementStore] so it shows in the in-app
/// Notifications list and bumps the bell badge. A background notification the
/// user never taps stays in the system tray only — we don't write from a
/// background isolate, which would risk the Hive box the main isolate holds
/// open.
///
/// Runs on Android AND iOS. Unlike the episode alerts this does not depend on
/// the app waking itself — APNs and FCM do the delivering — so the reason
/// [NotificationService]'s scheduled alerts stay Android-only does not apply.
class PushService {
  PushService._();
  static final PushService instance = PushService._();

  bool _inited = false;

  Future<void> init() async {
    if (_inited || !(Platform.isAndroid || Platform.isIOS)) return;
    _inited = true;
    final fm = FirebaseMessaging.instance;
    // Android 13+ POST_NOTIFICATIONS; on iOS this is the system prompt.
    await fm.requestPermission();
    if (Platform.isIOS) {
      // iOS keeps foreground pushes silent unless told otherwise. Letting the
      // system draw them is why NotificationService.showMessage stays
      // Android-only — otherwise every broadcast would appear twice.
      await fm.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );
    }
    // Subscribing needs a token, and on iOS a token needs APNs to be
    // configured for the Firebase project. Without it this throws, and an
    // un-caught throw here would take the rest of init (the listeners, and
    // the in-app Notifications list) with it.
    try {
      await fm.subscribeToTopic('all');
    } catch (_) {}
    unawaited(_bindAccount(fm));
    // Foreground: draw it (FCM stays silent up front) + record it.
    FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      // A comment push while the app is open only lights the bell and the inbox.
      if (n != null && !_isComment(m)) {
        NotificationService.instance.showMessage(
          id: m.hashCode & 0x7fffffff,
          title: n.title ?? 'Zangetsu',
          body: n.body ?? '',
          imageUrl: n.android?.imageUrl,
        );
      }
      if (_isComment(m)) unawaited(refreshCommentUnread());
      _record(m);
    });
    // Tapped from the tray (background), or launched by a tap while killed.
    FirebaseMessaging.onMessageOpenedApp.listen(_opened);
    final initial = await fm.getInitialMessage();
    if (initial != null) _opened(initial);
  }

  // ── comment notifications: this phone's token belongs to the signed-in account ──

  String? _token;

  bool get _loggedIn =>
      sl.isRegistered<AuthCubit>() && sl<AuthCubit>().state.isLoggedIn;

  Future<void> _bindAccount(FirebaseMessaging fm) async {
    if (!sl.isRegistered<AuthCubit>()) return;
    fm.onTokenRefresh.listen((t) {
      _token = t;
      if (_loggedIn) unawaited(_register());
    });
    var was = _loggedIn;
    if (was) unawaited(_register());
    sl<AuthCubit>().stream.listen((a) {
      if (a.isLoggedIn && !was) unawaited(_register());
      was = a.isLoggedIn;
    });
  }

  /// Updates the bell's dot from the server.
  Future<void> refreshCommentUnread() async {
    try {
      commentUnread.value = (await sl<CommentNotificationsApi>().list()).unread;
    } catch (_) {}
  }

  Future<void> _register() async {
    try {
      final token = _token ??= await FirebaseMessaging.instance.getToken();
      if (token == null) return;
      await sl<CommentNotificationsApi>().registerToken(
        token,
        Platform.isIOS ? 'ios' : 'android',
      );
      unawaited(refreshCommentUnread());
    } catch (_) {
      // retried on the next launch / login / token refresh
    }
  }

  /// Stops this phone getting the signed-in account's comment pushes. Called
  /// while the session still works, just before sign-out.
  Future<void> unregisterAccount() async {
    final token = _token;
    if (token == null || !sl.isRegistered<CommentNotificationsApi>()) return;
    try {
      await sl<CommentNotificationsApi>()
          .unregisterToken(token)
          .timeout(const Duration(seconds: 4));
    } catch (_) {}
  }

  static bool _isComment(RemoteMessage m) =>
      const {'reply', 'votes', 'moderation'}.contains(m.data['kind']);

  /// A tap on a notification: a comment one opens that title's Comments; the
  /// rest are recorded as announcements.
  void _opened(RemoteMessage m) {
    if (!_isComment(m)) return _record(m);
    openCommentThread(
      m.data['subject_key'],
      commentId: int.tryParse(m.data['comment_id'] ?? ''),
    );
  }

  /// Persist a received message to the in-app Notifications list. Idempotent
  /// (keyed by message id) so recording the same message twice is a no-op.
  void _record(RemoteMessage m) {
    final n = m.notification;
    if (n == null || (n.title == null && n.body == null) || _isComment(m)) {
      return;
    }
    try {
      final store = sl<AnnouncementStore>();
      final id = 'push_${m.messageId ?? m.hashCode}';
      if (store.has(id)) return;
      final rawLink = m.data['url'] ?? m.data['link'];
      final link = rawLink is String &&
              (rawLink.startsWith('http://') || rawLink.startsWith('https://'))
          ? rawLink
          : null;
      unawaited(store.saveNew(
        Announcement(
          id: id,
          title: n.title ?? 'Zangetsu',
          body: n.body ?? '',
          actionLabel: link != null ? 'Open' : null,
          actionUrl: link,
          date: _today(m.sentTime),
          imageUrl: n.android?.imageUrl,
        ),
        m.sentTime?.millisecondsSinceEpoch ??
            DateTime.now().millisecondsSinceEpoch,
      ));
    } catch (_) {}
  }

  static String _today(DateTime? t) {
    final d = t ?? DateTime.now();
    final mm = d.month.toString().padLeft(2, '0');
    final dd = d.day.toString().padLeft(2, '0');
    return '${d.year}-$mm-$dd';
  }
}
