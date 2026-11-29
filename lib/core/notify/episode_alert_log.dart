import 'dart:convert';

import '../announce/announcement.dart';
import '../mode/content_mode.dart';
import 'cs_notify.dart';
import 'subscription_store.dart';

/// Puts every "new episode / chapter" alert into the Notifications list as well
/// as the system tray, so it can be found again after the tray notification is
/// swiped away. The list is the user's: an alert stays until they delete it.
///
/// The id is one per show and episode number, so a re-check or a second device
/// can't add it twice, and an alert the user deleted is not added back
/// ([AnnouncementStore.has] also answers "deleted").
class EpisodeAlertLog {
  EpisodeAlertLog(this._store);

  final AnnouncementStore _store;

  static String idFor(String sourceId, String url, int number) =>
      'ep:$sourceId|$url|$number';

  /// Records one alert. Never throws: the list is a convenience and must not
  /// break the check that found the episode.
  Future<void> record({
    required String sourceId,
    required String url,
    required String title,
    required int number,
    required ContentMode mode,
    String? cover,
    Map<String, String>? coverHeaders,
    DateTime? at,
  }) async {
    try {
      final reading = mode != ContentMode.anime;
      final when = at ?? DateTime.now();
      await _store.saveNew(
        Announcement(
          id: idFor(sourceId, url, number),
          title: title.isEmpty
              ? (reading ? 'New chapter' : 'New episode')
              : title,
          body: '${reading ? 'Chapter' : 'Episode'} $number is out',
          type: 'episode',
          date:
              '${when.year}-${when.month.toString().padLeft(2, '0')}-'
              '${when.day.toString().padLeft(2, '0')}',
          imageUrl: (cover == null || cover.isEmpty) ? null : cover,
          sourceId: sourceId,
          showUrl: url,
          mode: mode.name,
          imageHeaders: coverHeaders,
        ),
        when.millisecondsSinceEpoch,
      );
    } catch (_) {}
  }

  /// CloudStream shows are checked by a native background job that can run with
  /// the app closed, so it can't write here. It queues what it found; this reads
  /// the queue (and empties it) and records each one. Call on launch and resume.
  Future<void> recordPendingFromNative(SubscriptionStore subs) async {
    final raw = await CsNotify.takePendingAlerts();
    if (raw == null || raw.isEmpty) return;
    await recordFromJson(raw, subs);
  }

  /// Records the queue [raw] (`[{apiName, url, title, episode, at}]`). Anything
  /// malformed is skipped.
  Future<void> recordFromJson(String raw, SubscriptionStore subs) async {
    final List<dynamic> list;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      list = decoded;
    } catch (_) {
      return;
    }
    for (final item in list) {
      if (item is! Map) continue;
      final api = (item['apiName'] ?? '').toString();
      final url = (item['url'] ?? '').toString();
      final number = (item['episode'] as num?)?.toInt() ?? 0;
      if (api.isEmpty || url.isEmpty || number <= 0) continue;
      final sourceId = 'cs:$api';
      Subscription? sub;
      for (final s in subs.all()) {
        if (s.sourceId == sourceId && s.url == url) {
          sub = s;
          break;
        }
      }
      await record(
        sourceId: sourceId,
        url: url,
        title: sub?.title ?? (item['title'] ?? '').toString(),
        number: number,
        mode: sub?.mode ?? ContentMode.anime,
        cover: sub?.cover,
        coverHeaders: sub?.coverHeaders,
        at: DateTime.fromMillisecondsSinceEpoch(
          (item['at'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
  }
}
