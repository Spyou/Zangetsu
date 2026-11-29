import '../announce/announcement.dart';
import '../mode/content_mode.dart';
import '../notify/subscription_store.dart';

/// The "Notifications & subscribed shows" backup bundle: the shows you get
/// new-episode alerts for, and your Notifications list.
///
/// Restore only adds, with one exception that is deliberate: a notification the
/// backup says you DELETED is deleted here too. The announcements feed is
/// fetched on first launch, before any restore, so without this a reinstall
/// would put back what you had cleared.
class NotificationsBackup {
  NotificationsBackup({
    required SubscriptionStore Function() subscriptions,
    required AnnouncementStore Function() announcements,
    this.onSubscriptionsChanged,
  }) : _subscriptions = subscriptions,
       _announcements = announcements;

  final SubscriptionStore Function() _subscriptions;
  final AnnouncementStore Function() _announcements;

  /// Called after a restore added or changed subscriptions, with the full list,
  /// so the CloudStream background job (native) learns about them too.
  final Future<void> Function(List<Subscription> all)? onSubscriptionsChanged;

  /// Keys:
  /// - `subscriptions` — each as `Subscription.toMap`.
  /// - `notifications` — each as stored, including `seen` and `receivedAt`.
  /// - `deleted` — ids of notifications the user deleted.
  Map<String, dynamic> build() => {
    'subscriptions': [for (final s in _subscriptions().all()) s.toMap()],
    'notifications': _announcements().rows(),
    'deleted': _announcements().deletedIds(),
  };

  /// Merges [data] in. Bad entries are skipped; returns what could not be
  /// restored, for the result dialog.
  Future<List<String>> merge(Map<String, dynamic> data) async {
    final failures = <String>[];
    final subs = _subscriptions();
    final feed = _announcements();

    // Subscribed shows: add the missing ones; where both sides have it, the
    // larger episode count wins so a restore can't re-announce old episodes.
    var changed = false;
    final rawSubs = data['subscriptions'];
    if (rawSubs is List) {
      for (final raw in rawSubs) {
        if (raw is! Map) continue;
        try {
          final incoming = Subscription.fromMap(raw);
          if (incoming.sourceId.isEmpty || incoming.url.isEmpty) continue;
          Subscription? local;
          for (final s in subs.all()) {
            if (s.sourceId == incoming.sourceId && s.url == incoming.url) {
              local = s;
              break;
            }
          }
          if (local == null) {
            await subs.add(incoming);
            changed = true;
          } else if (incoming.lastCount > local.lastCount) {
            await subs.setCount(local.sourceId, local.url, incoming.lastCount);
            changed = true;
          }
        } catch (_) {
          failures.add('A subscribed show');
        }
      }
    }
    if (changed) {
      try {
        await onSubscriptionsChanged?.call(subs.all());
      } catch (_) {}
    }

    // Deletions first, so a notification that is both listed and deleted in the
    // backup ends up deleted.
    final deleted = data['deleted'];
    if (deleted is List) {
      for (final id in deleted) {
        if (id is! String) continue;
        try {
          await feed.applyDeleted(id);
        } catch (_) {
          failures.add('A deleted notification');
        }
      }
    }
    final rows = data['notifications'];
    if (rows is List) {
      for (final raw in rows) {
        if (raw is! Map) continue;
        try {
          await feed.restoreRow(_clean(raw));
        } catch (_) {
          failures.add('A notification');
        }
      }
    }
    return failures;
  }

  /// A row from a backup, reduced to the fields we know and the right types, so a
  /// hand-edited or newer file can't put junk into the list.
  static Map<String, dynamic> _clean(Map raw) {
    String? str(String k) {
      final v = raw[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    final headers = raw['imageHeaders'];
    return {
      'id': (raw['id'] ?? '').toString(),
      'title': (raw['title'] ?? '').toString(),
      'body': (raw['body'] ?? '').toString(),
      'type': (raw['type'] ?? 'info').toString(),
      'actionLabel': str('actionLabel'),
      'actionUrl': _webUrl(str('actionUrl')),
      'date': str('date'),
      'imageUrl': str('imageUrl'),
      if (str('sourceId') != null) 'sourceId': str('sourceId'),
      if (str('showUrl') != null) 'showUrl': str('showUrl'),
      if (ContentMode.values.any((m) => m.name == raw['mode']))
        'mode': raw['mode'],
      if (headers is Map)
        'imageHeaders': headers.map((k, v) => MapEntry('$k', '$v')),
      'seen': raw['seen'] == true,
      'receivedAt': raw['receivedAt'] is num
          ? (raw['receivedAt'] as num).toInt()
          : 0,
    };
  }

  /// Only real web links ever open from a notification (see [Announcement]).
  static String? _webUrl(String? u) =>
      u != null && (u.startsWith('http://') || u.startsWith('https://'))
      ? u
      : null;
}
