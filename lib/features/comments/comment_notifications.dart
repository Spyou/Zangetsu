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
    this.detail,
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
    detail: j['detail'] as String?,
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

  /// Votes: the milestone ("10"). Moderation: what happened (removed, hidden,
  /// ai_hidden, reported, banned, unbanned, promoted).
  final String? detail;
  final String? subjectKey;
  final int? threadId;
  final int? commentId;

  bool get isReply => kind == 'reply';

  /// The same row, shown as read (the server already did that).
  CommentNotification asRead() => CommentNotification(
    id: id,
    kind: kind,
    actorName: actorName,
    at: at,
    read: true,
    preview: preview,
    detail: detail,
    subjectKey: subjectKey,
    threadId: threadId,
    commentId: commentId,
  );

  String get title => switch (kind) {
    'votes' => 'Your comment reached $detail upvotes',
    'moderation' => switch (detail) {
      'removed' => 'A moderator removed your comment',
      'hidden' => 'A moderator hid your comment',
      'ai_hidden' => 'Your comment is hidden pending review',
      'reported' => 'Your comment is hidden after reports',
      'banned' => 'Commenting is turned off for you',
      'unbanned' => 'You can comment again',
      'promoted' => 'You are now a moderator',
      _ => 'Update on your comments',
    },
    _ => '$actorName replied to your comment',
  };

  /// "Episode 4", "Chapter 12", "S1 E2" from the thread key, or null for a movie / unknown.
  String? get where => commentPlace(subjectKey);
}

/// "Episode 4", "Chapter 12", "S1 E2" from a thread key, or null for a movie / unknown.
String? commentPlace(String? k) {
  if (k == null) return null;
  final ep = RegExp(r':ep:(\d+)$').firstMatch(k);
  if (ep != null) return 'Episode ${ep.group(1)}';
  final ch = RegExp(r':ch:(\d+)$').firstMatch(k);
  if (ch != null) return 'Chapter ${ch.group(1)}';
  final tv = RegExp(r':s(\d+)e(\d+)$').firstMatch(k);
  if (tv != null) return 'S${tv.group(1)} E${tv.group(2)}';
  return null;
}

/// A thread whose reply notifications are switched off.
class MutedThread {
  const MutedThread({required this.threadId, this.subjectKey, this.preview});
  factory MutedThread.fromJson(Map<String, dynamic> j) => MutedThread(
    threadId: (j['thread_id'] as num).toInt(),
    subjectKey: j['subject_key'] as String?,
    preview: j['preview'] as String?,
  );
  final int threadId;
  final String? subjectKey;

  /// The first words of the top comment; null when it is gone or a spoiler.
  final String? preview;
}

typedef CommentNotificationsPage = ({
  List<CommentNotification> items,
  int? next,
  int unread,
});

class NotifPrefs {
  const NotifPrefs({
    this.replies = true,
    this.votes = true,
    this.moderation = true,
    this.previews = true,
  });
  factory NotifPrefs.fromJson(Map<String, dynamic> j) => NotifPrefs(
    replies: j['replies'] != false,
    votes: j['votes'] != false,
    moderation: j['moderation'] != false,
    previews: j['previews'] != false,
  );
  final bool replies;
  final bool votes;
  final bool moderation;
  final bool previews;

  NotifPrefs copyWith({
    bool? replies,
    bool? votes,
    bool? moderation,
    bool? previews,
  }) => NotifPrefs(
    replies: replies ?? this.replies,
    votes: votes ?? this.votes,
    moderation: moderation ?? this.moderation,
    previews: previews ?? this.previews,
  );
}

abstract interface class CommentNotificationsApi {
  Future<void> registerToken(String token, String platform);
  Future<void> unregisterToken(String token);
  Future<CommentNotificationsPage> list({int? after});
  Future<void> markRead([List<int>? ids]);
  Future<NotifPrefs> prefs();

  /// Stops (or, with [muted] false, resumes) reply notifications from one thread; any comment of it will do.
  Future<void> muteThread(int commentId, {bool muted = true});
  Future<List<MutedThread>> mutedThreads();
  Future<void> setPrefs({
    bool? replies,
    bool? votes,
    bool? moderation,
    bool? previews,
  });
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
  Future<void> muteThread(int commentId, {bool muted = true}) =>
      _rpc('comments_mute_thread', {'p_thread': commentId, 'p_muted': muted});

  @override
  Future<List<MutedThread>> mutedThreads() async => [
    for (final e in (await _rpc('comments_muted_threads') as List? ?? const []))
      MutedThread.fromJson(Map<String, dynamic>.from(e as Map)),
  ];

  @override
  Future<NotifPrefs> prefs() async => NotifPrefs.fromJson(
    Map<String, dynamic>.from(
      await _rpc('comments_notif_prefs_get') as Map? ?? {},
    ),
  );

  @override
  Future<void> setPrefs({
    bool? replies,
    bool? votes,
    bool? moderation,
    bool? previews,
  }) => _rpc('comments_notif_prefs_set', {
    'p_replies': ?replies,
    'p_votes': ?votes,
    'p_moderation': ?moderation,
    'p_previews': ?previews,
  });
}

/// How many comment notifications are unread, for the bell's dot. Updated whenever the list is loaded.
final ValueNotifier<int> commentUnread = ValueNotifier<int>(0);
