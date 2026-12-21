import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;

import 'comments_api.dart';

/// One row of the comment inbox (what happened to one of your comments).
class CommentNotification {
  const CommentNotification({
    required this.id,
    required this.kind,
    required this.actorName,
    required this.at,
    required this.read,
    this.preview,
    this.subjectKey,
    this.threadId,
    this.commentId,
  });

  factory CommentNotification.fromJson(
    Map<String, dynamic> j,
  ) => CommentNotification(
    id: (j['id'] as num).toInt(),
    kind: j['kind'] as String? ?? 'reply',
    actorName: j['actor_name'] as String? ?? 'Someone',
    at: DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.now(),
    read: j['read'] == true,
    preview: j['preview'] as String?,
    subjectKey: j['subject_key'] as String?,
    threadId: (j['thread_id'] as num?)?.toInt(),
    commentId: (j['comment_id'] as num?)?.toInt(),
  );

  final int id;
  final String kind;
  final String actorName;
  final DateTime at;
  final bool read;
  final String? preview;
  final String? subjectKey;
  final int? threadId;
  final int? commentId;

  String get title => '$actorName replied to your comment';

  /// "Episode 4", "Chapter 12", "S1 E2" from the thread key, or null for a movie / unknown.
  String? get where {
    final k = subjectKey;
    if (k == null) return null;
    final ep = RegExp(r':ep:(\d+)$').firstMatch(k);
    if (ep != null) return 'Episode ${ep.group(1)}';
    final ch = RegExp(r':ch:(\d+)$').firstMatch(k);
    if (ch != null) return 'Chapter ${ch.group(1)}';
    final tv = RegExp(r':s(\d+)e(\d+)$').firstMatch(k);
    if (tv != null) return 'S${tv.group(1)} E${tv.group(2)}';
    return null;
  }
}

typedef CommentNotificationsPage = ({
  List<CommentNotification> items,
  int? next,
  int unread,
});

class NotifPrefs {
  const NotifPrefs({this.replies = true, this.previews = true});
  factory NotifPrefs.fromJson(Map<String, dynamic> j) => NotifPrefs(
    replies: j['replies'] != false,
    previews: j['previews'] != false,
  );
  final bool replies;
  final bool previews;
}

abstract interface class CommentNotificationsApi {
  Future<void> registerToken(String token, String platform);
  Future<void> unregisterToken(String token);
  Future<CommentNotificationsPage> list({int? after});
  Future<void> markRead([List<int>? ids]);
  Future<NotifPrefs> prefs();
  Future<void> setPrefs({bool? replies, bool? previews});
}

class PostgrestCommentNotificationsApi implements CommentNotificationsApi {
  PostgrestCommentNotificationsApi(
    this._client,
    this._token, {
    this.refreshToken,
  });
  final PostgrestClient _client;
  final String? Function() _token;
  final Future<String?> Function()? refreshToken;

  Future<Object?> _rpc(String fn, [Map<String, dynamic>? p]) =>
      commentsRpc(_client, _token, fn, p, refreshToken);

  @override
  Future<void> registerToken(String token, String platform) => _rpc(
    'comments_register_push_token',
    {'p_token': token, 'p_platform': platform},
  );

  @override
  Future<void> unregisterToken(String token) =>
      _rpc('comments_unregister_push_token', {'p_token': token});

  @override
  Future<CommentNotificationsPage> list({int? after}) async {
    final r =
        await _rpc('comments_notifications', {'p_limit': 30, 'p_after': ?after})
            as Map?;
    return (
      items: [
        for (final e in (r?['items'] as List? ?? const []))
          CommentNotification.fromJson(Map<String, dynamic>.from(e as Map)),
      ],
      next: (r?['next'] as num?)?.toInt(),
      unread: (r?['unread'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  Future<void> markRead([List<int>? ids]) =>
      _rpc('comments_notifications_read', {'p_ids': ids});

  @override
  Future<NotifPrefs> prefs() async => NotifPrefs.fromJson(
    Map<String, dynamic>.from(
      await _rpc('comments_notif_prefs_get') as Map? ?? {},
    ),
  );

  @override
  Future<void> setPrefs({bool? replies, bool? previews}) => _rpc(
    'comments_notif_prefs_set',
    {'p_replies': ?replies, 'p_previews': ?previews},
  );
}

/// How many comment notifications are unread, for the bell's dot. Updated whenever the list is loaded.
final ValueNotifier<int> commentUnread = ValueNotifier<int>(0);
