import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;

import '../announce/announcement.dart';
import '../hive/hive_key.dart';
import '../mode/content_mode.dart';
import '../supabase/cloud_postgrest.dart';
import '../supabase/supabase_service.dart';
import 'subscription_store.dart';

/// The wire to the two cloud tables (`subscriptions`, `notifications`). Thin on
/// purpose; [NotifySync] owns the rules.
abstract class NotifyRemote {
  Future<List<Map<String, dynamic>>> subscriptions(String uid);
  Future<List<Map<String, dynamic>>> notifications(String uid);
  Future<void> upsertSubscriptions(List<Map<String, dynamic>> rows);
  Future<void> upsertNotifications(List<Map<String, dynamic>> rows);
}

/// [NotifyRemote] over the VPS (or Supabase) the app already talks to.
class CloudNotifyRemote implements NotifyRemote {
  CloudNotifyRemote(
    SupabaseService service, {
    PostgrestClient? vpsClient,
    String? Function()? accessToken,
  }) : _cloud = CloudPostgrest(
         service,
         vpsClient: vpsClient,
         accessToken: accessToken,
       );

  final CloudPostgrest _cloud;

  static const int _page = 500;

  Future<List<Map<String, dynamic>>> _all(String table, String uid) async {
    final out = <Map<String, dynamic>>[];
    for (var from = 0; ; from += _page) {
      final res = await _cloud
          .from(table)
          .select()
          .eq('user_key', uid)
          .order('id')
          .range(from, from + _page - 1);
      final rows = (res as List).cast<Map<String, dynamic>>();
      out.addAll(rows);
      if (rows.length < _page) return out;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> subscriptions(String uid) =>
      _all('subscriptions', uid);

  @override
  Future<List<Map<String, dynamic>>> notifications(String uid) =>
      _all('notifications', uid);

  @override
  Future<void> upsertSubscriptions(List<Map<String, dynamic>> rows) =>
      _cloud.from('subscriptions').upsert(rows);

  @override
  Future<void> upsertNotifications(List<Map<String, dynamic>> rows) =>
      _cloud.from('notifications').upsert(rows);
}

/// Keeps subscribed shows and the Notifications list in step with the account,
/// so they come back after a reinstall.
///
/// Both stores stay the source of truth on the phone; this only moves changes
/// both ways. It never deletes cloud rows: a removal is a row with `deleted_at`,
/// so a stale copy elsewhere can't bring it back. Best-effort: a failed request
/// leaves the difference in place and the next [reconcile] repairs it, so there
/// is no separate retry queue to get out of step.
class NotifySync {
  NotifySync({
    required NotifyRemote remote,
    required SubscriptionStore subscriptions,
    required AnnouncementStore announcements,
    required String? Function() currentUserId,
    this.onSubscriptionsChanged,
    this.sourceName,
    DateTime Function()? clock,
    this.pushDelay = const Duration(seconds: 2),
  }) : _remote = remote,
       _subs = subscriptions,
       _feed = announcements,
       _uid = currentUserId,
       _clock = clock ?? DateTime.now;

  final NotifyRemote _remote;
  final SubscriptionStore _subs;
  final AnnouncementStore _feed;
  final String? Function() _uid;
  final DateTime Function() _clock;
  final Duration pushDelay;

  /// Told after a reconcile changed subscriptions, so the CloudStream
  /// background job (native) learns about them.
  final Future<void> Function(List<Subscription> all)? onSubscriptionsChanged;

  /// The real name of a source on THIS phone, for shows saved before their name
  /// was kept. Null when the source isn't here or has no better name than its id.
  final String? Function(String sourceId)? sourceName;

  static const String _metaBox = 'library_sync_meta';
  static const String _lastSyncKey = 'notify_last_sync';
  static const String _userKey = 'notify_sync_user';

  bool _running = false;

  // ── account changes ─────────────────────────────────────────────────────

  /// Called whenever a user is signed in. If it is a DIFFERENT account from the
  /// one this phone last synced for, the local lists belong to the other person:
  /// they are wiped first, so nothing of theirs is uploaded into this account.
  /// A phone that was never signed in (a guest) keeps its lists, and they are
  /// uploaded by the reconcile that follows.
  Future<void> adoptUser(String uid) async {
    final meta = Hive.isBoxOpen(_metaBox) ? Hive.box(_metaBox) : null;
    final last = meta?.get(_userKey) as String?;
    if (last != null && last != uid) {
      await _subs.clearLocal();
      await _feed.clearLocal();
      await meta?.delete(_lastSyncKey);
      await _notifyChanged();
    }
    await meta?.put(_userKey, uid);
  }

  /// Signing out: the lists belong to the account that just left.
  Future<void> forgetUser() async {
    final meta = Hive.isBoxOpen(_metaBox) ? Hive.box(_metaBox) : null;
    if (meta?.get(_userKey) == null) return; // a guest: nothing to wipe
    // Never reached the account (offline, or the cloud tables aren't there yet):
    // this phone is the only copy, so keep it. If a different account signs in
    // next, [adoptUser] still keeps theirs apart.
    if (meta?.get(_lastSyncKey) == null) return;
    await _subs.clearLocal();
    await _feed.clearLocal();
    await meta?.delete(_userKey);
    await meta?.delete(_lastSyncKey);
    await _notifyChanged();
  }

  // ── reconcile: pull, merge into the phone, push what the account lacks ──

  Future<void> reconcileIfStale({
    Duration maxAge = const Duration(hours: 6),
  }) async {
    final meta = Hive.isBoxOpen(_metaBox) ? Hive.box(_metaBox) : null;
    final last = meta?.get(_lastSyncKey) as int?;
    if (last != null) {
      final age = _clock().millisecondsSinceEpoch - last;
      if (age >= 0 && age < maxAge.inMilliseconds) return;
    }
    await reconcile();
  }

  Future<void> reconcile() async {
    final uid = _uid();
    if (uid == null || _running) return;
    _running = true;
    try {
      final subRows = await _remote.subscriptions(uid);
      final noteRows = await _remote.notifications(uid);
      final subPush = await _mergeSubscriptions(uid, subRows);
      final notePush = await _mergeNotifications(uid, noteRows);
      await _pushSubscriptions(subPush);
      await _pushNotifications(notePush);
      if (Hive.isBoxOpen(_metaBox)) {
        await Hive.box(
          _metaBox,
        ).put(_lastSyncKey, _clock().millisecondsSinceEpoch);
      }
    } catch (e) {
      debugPrint('[notify_sync] reconcile failed: $e');
    } finally {
      _running = false;
    }
  }

  Future<void> _notifyChanged() async {
    try {
      await onSubscriptionsChanged?.call(_subs.all());
    } catch (_) {}
  }

  // ── subscriptions ───────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> _mergeSubscriptions(
    String uid,
    List<Map<String, dynamic>> cloud,
  ) async {
    final push = <Map<String, dynamic>>[];
    final seen = <String>{};
    var changed = false;
    for (final row in cloud) {
      final sourceId = (row['source_id'] ?? '').toString();
      final url = (row['url'] ?? '').toString();
      if (sourceId.isEmpty || url.isEmpty) continue;
      seen.add(subId(sourceId, url));
      final local = _local(sourceId, url);
      final removedLocally = _subs.removedAt(sourceId, url);
      final deletedAt = _ms(row['deleted_at']);
      final cloudAt = _ms(row['updated_at']) ?? 0;

      if (deletedAt != null) {
        // The account says unsubscribed. A subscribe made here AFTER that wins.
        if (local != null && (local.updatedAt ?? 0) > deletedAt) {
          push.add(_subRow(uid, local));
        } else {
          if (local != null) changed = true;
          if (local != null || removedLocally == null) {
            await _subs.applyRemovedAt(sourceId, url, deletedAt);
          }
        }
        continue;
      }
      // The account says subscribed.
      if (removedLocally != null && removedLocally >= cloudAt) {
        // Unsubscribed here, after the account's copy: that wins.
        push.add(_removedRow(uid, sourceId, url, removedLocally));
      } else if (local == null) {
        if (removedLocally != null) await _subs.clearRemoval(sourceId, url);
        await _subs.put(_fromRow(row));
        changed = true;
      } else if (row['last_count'] is num &&
          (row['last_count'] as num).toInt() > local.lastCount) {
        // The larger count wins, so a reinstall can't announce old episodes.
        await _subs.setCount(sourceId, url, (row['last_count'] as num).toInt());
        changed = true;
      } else if (local.lastCount >
          ((row['last_count'] as num?)?.toInt() ?? 0)) {
        push.add(_subRow(uid, local));
      }
    }
    // Here but not in the account yet.
    for (final s in _subs.all()) {
      if (!seen.contains(subId(s.sourceId, s.url))) push.add(_subRow(uid, s));
    }
    for (final r in _subs.removals()) {
      if (!seen.contains(subId(r.sourceId, r.url))) {
        push.add(_removedRow(uid, r.sourceId, r.url, r.at));
      }
    }
    if (changed) await _notifyChanged();
    return push;
  }

  Subscription? _local(String sourceId, String url) {
    for (final s in _subs.all()) {
      if (s.sourceId == sourceId && s.url == url) return s;
    }
    return null;
  }

  /// The row id for a show: the same safe key the local box uses.
  static String subId(String sourceId, String url) => hiveKey('$sourceId|$url');

  Map<String, dynamic> _subRow(String uid, Subscription s) => {
    'user_key': uid,
    'profile_id': '',
    'id': subId(s.sourceId, s.url),
    'source_id': s.sourceId,
    'source_name':
        s.sourceName ??
        sourceName?.call(s.sourceId) ??
        (s.sourceId.startsWith('cs:') ? s.sourceId.substring(3) : ''),
    'url': s.url,
    'title': s.title,
    'cover': s.cover,
    'cover_headers': s.coverHeaders,
    'last_count': s.lastCount,
    'mode': s.mode.name,
    'updated_at': _iso(s.updatedAt),
    'deleted_at': null,
  };

  Map<String, dynamic> _removedRow(
    String uid,
    String sourceId,
    String url,
    int at,
  ) => {
    'user_key': uid,
    'profile_id': '',
    'id': subId(sourceId, url),
    'source_id': sourceId,
    'url': url,
    'title': '',
    'updated_at': _iso(at),
    'deleted_at': _iso(at),
  };

  Subscription _fromRow(Map<String, dynamic> row) => Subscription(
    sourceId: row['source_id'].toString(),
    url: row['url'].toString(),
    title: (row['title'] ?? '').toString(),
    cover: row['cover'] as String?,
    coverHeaders: row['cover_headers'] is Map
        ? (row['cover_headers'] as Map).map((k, v) => MapEntry('$k', '$v'))
        : null,
    lastCount: (row['last_count'] as num?)?.toInt() ?? 0,
    mode: ContentMode.values.firstWhere(
      (m) => m.name == row['mode'],
      orElse: () => ContentMode.anime,
    ),
    updatedAt: _ms(row['updated_at']),
    sourceName:
        row['source_name'] is String &&
            (row['source_name'] as String).isNotEmpty
        ? row['source_name'] as String
        : null,
  );

  // ── notifications ───────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> _mergeNotifications(
    String uid,
    List<Map<String, dynamic>> cloud,
  ) async {
    final push = <Map<String, dynamic>>[];
    final seen = <String>{};
    final localRows = {
      for (final r in _feed.rows()) (r['id'] ?? '').toString(): r,
    };
    for (final row in cloud) {
      final refId = (row['ref_id'] ?? '').toString();
      if (refId.isEmpty) continue;
      seen.add(refId);
      final deletedAt = _ms(row['deleted_at']);
      if (deletedAt != null) {
        if (!_feed.isDeleted(refId) || localRows.containsKey(refId)) {
          await _feed.applyDeletedAt(refId, deletedAt);
        }
        continue;
      }
      if (_feed.isDeleted(refId)) {
        // Deleted here, and the account hasn't heard yet.
        push.add(_noteRemovedRow(uid, refId, _deletedAtOf(refId)));
        continue;
      }
      final local = localRows[refId];
      if (local == null) {
        await _feed.restoreRow(_noteFromRow(row));
      } else {
        final cloudSeen = row['seen'] == true;
        final localSeen = local['seen'] == true;
        if (cloudSeen && !localSeen) {
          await _feed.markSeen(refId);
        } else if (localSeen && !cloudSeen) {
          push.add(_noteRow(uid, local));
        }
      }
    }
    for (final r in localRows.values) {
      final id = (r['id'] ?? '').toString();
      if (!seen.contains(id)) push.add(_noteRow(uid, r));
    }
    for (final d in _feed.deletions()) {
      if (!seen.contains(d.id)) push.add(_noteRemovedRow(uid, d.id, d.at));
    }
    return push;
  }

  int _deletedAtOf(String id) {
    for (final d in _feed.deletions()) {
      if (d.id == id) return d.at;
    }
    return _clock().millisecondsSinceEpoch;
  }

  Map<String, dynamic> _noteRow(String uid, Map raw) => {
    'user_key': uid,
    'id': hiveKey((raw['id'] ?? '').toString()),
    'ref_id': (raw['id'] ?? '').toString(),
    'title': (raw['title'] ?? '').toString(),
    'body': (raw['body'] ?? '').toString(),
    'type': (raw['type'] ?? 'info').toString(),
    'action_label': raw['actionLabel'],
    'action_url': raw['actionUrl'],
    'date': raw['date'],
    'image_url': raw['imageUrl'],
    'image_headers': raw['imageHeaders'],
    'source_id': raw['sourceId'],
    'show_url': raw['showUrl'],
    'mode': raw['mode'],
    'seen': raw['seen'] == true,
    'received_at': raw['receivedAt'] is num
        ? (raw['receivedAt'] as num).toInt()
        : 0,
    'updated_at': _iso(null),
    'deleted_at': null,
  };

  Map<String, dynamic> _noteRemovedRow(String uid, String id, int at) => {
    'user_key': uid,
    'id': hiveKey(id),
    'ref_id': id,
    'title': '',
    'updated_at': _iso(at),
    'deleted_at': _iso(at),
  };

  Map<String, dynamic> _noteFromRow(Map<String, dynamic> row) => {
    'id': row['ref_id'],
    'title': row['title'],
    'body': row['body'],
    'type': row['type'],
    'actionLabel': row['action_label'],
    'actionUrl': row['action_url'],
    'date': row['date'],
    'imageUrl': row['image_url'],
    'imageHeaders': row['image_headers'],
    'sourceId': row['source_id'],
    'showUrl': row['show_url'],
    'mode': row['mode'],
    'seen': row['seen'] == true,
    'receivedAt': row['received_at'],
  };

  // ── pushing ─────────────────────────────────────────────────────────────

  static const int _batch = 200;

  Future<void> _pushSubscriptions(List<Map<String, dynamic>> rows) async {
    for (var i = 0; i < rows.length; i += _batch) {
      await _remote.upsertSubscriptions(
        rows.sublist(i, (i + _batch).clamp(0, rows.length)),
      );
    }
  }

  Future<void> _pushNotifications(List<Map<String, dynamic>> rows) async {
    for (var i = 0; i < rows.length; i += _batch) {
      await _remote.upsertNotifications(
        rows.sublist(i, (i + _batch).clamp(0, rows.length)),
      );
    }
  }

  // ── pushing changes as they happen ──────────────────────────────────────

  final Set<String> _dirtySubs = {};
  final Set<String> _dirtyNotes = {};
  Timer? _timer;
  final List<StreamSubscription<BoxEvent>> _watches = [];

  /// Watches both boxes and sends each change a moment after it happens.
  /// Without this, a delete would only reach the account at the next reconcile.
  void start() {
    if (_watches.isNotEmpty) return;
    if (Hive.isBoxOpen(SubscriptionStore.boxName)) {
      _watches.add(
        Hive.box(SubscriptionStore.boxName).watch().listen((e) {
          _dirtySubs.add('${e.key}');
          _schedule();
        }),
      );
    }
    if (Hive.isBoxOpen(AnnouncementStore.boxName)) {
      _watches.add(
        Hive.box(AnnouncementStore.boxName).watch().listen((e) {
          _dirtyNotes.add('${e.key}');
          _schedule();
        }),
      );
    }
  }

  void stop() {
    _timer?.cancel();
    for (final w in _watches) {
      w.cancel();
    }
    _watches.clear();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer(pushDelay, () => unawaited(_flush()));
  }

  Future<void> _flush() async {
    final uid = _uid();
    final subKeys = _dirtySubs.toList();
    final noteKeys = _dirtyNotes.toList();
    _dirtySubs.clear();
    _dirtyNotes.clear();
    if (uid == null || (subKeys.isEmpty && noteKeys.isEmpty)) return;
    try {
      final subs = <Map<String, dynamic>>[];
      if (subKeys.isNotEmpty && Hive.isBoxOpen(SubscriptionStore.boxName)) {
        final box = Hive.box(SubscriptionStore.boxName);
        for (final k in subKeys) {
          final v = box.get(k);
          if (v is Map) {
            subs.add(_subRow(uid, Subscription.fromMap(v)));
          } else if (v is List && v.length >= 3 && v[0] is String) {
            subs.add(
              _removedRow(
                uid,
                v[0] as String,
                v[1].toString(),
                (v[2] as num?)?.toInt() ?? 0,
              ),
            );
          }
        }
      }
      final notes = <Map<String, dynamic>>[];
      if (noteKeys.isNotEmpty && Hive.isBoxOpen(AnnouncementStore.boxName)) {
        final box = Hive.box(AnnouncementStore.boxName);
        for (final k in noteKeys) {
          final v = box.get(k);
          if (v is Map) {
            notes.add(_noteRow(uid, v));
          } else if (v is List && v.length >= 2 && v[0] is String) {
            notes.add(
              _noteRemovedRow(
                uid,
                v[0] as String,
                (v[1] as num?)?.toInt() ?? 0,
              ),
            );
          }
        }
      }
      if (subs.isNotEmpty) await _pushSubscriptions(subs);
      if (notes.isNotEmpty) await _pushNotifications(notes);
    } catch (e) {
      // Left for the next reconcile, which diffs against the account.
      debugPrint('[notify_sync] push failed: $e');
    }
  }

  // ── small helpers ───────────────────────────────────────────────────────

  static int? _ms(Object? iso) {
    if (iso is! String || iso.isEmpty) return null;
    return DateTime.tryParse(iso)?.millisecondsSinceEpoch;
  }

  String _iso(int? ms) => DateTime.fromMillisecondsSinceEpoch(
    ms ?? _clock().millisecondsSinceEpoch,
    isUtc: true,
  ).toIso8601String();
}
