/// What the comments server sends back, as plain Dart.
library;

/// Mod and admin get a small chip next to their name; everyone else has none.
enum CommentBadge { mod, admin }

class CommentAuthor {
  const CommentAuthor({required this.name, this.avatar, this.photoUrl});

  factory CommentAuthor.fromJson(Map<String, dynamic> json) => CommentAuthor(
    name: json['name'] as String? ?? '[deleted user]',
    avatar: (json['avatar'] as num?)?.toInt(),
    photoUrl: json['photo_url'] as String?,
  );

  final String name;
  final int? avatar;
  final String? photoUrl;
}

/// What the profile card shows about a commenter (never their account key).
class CommentProfile {
  const CommentProfile({
    required this.author,
    this.badge,
    this.joined,
    this.comments = 0,
    this.votes = 0,
    this.mine = false,
    this.blocked = false,
  });

  factory CommentProfile.fromJson(Map<String, dynamic> j) => CommentProfile(
    author: CommentAuthor.fromJson(j),
    badge: switch (j['badge']) {
      'admin' => CommentBadge.admin,
      'mod' => CommentBadge.mod,
      _ => null,
    },
    joined: DateTime.tryParse('${j['joined'] ?? ''}')?.toLocal(),
    comments: (j['comments'] as num?)?.toInt() ?? 0,
    votes: (j['votes'] as num?)?.toInt() ?? 0,
    mine: j['mine'] == true,
    blocked: j['blocked'] == true,
  );

  final CommentAuthor author;
  final CommentBadge? badge;
  final DateTime? joined;
  final int comments;
  final int votes;
  final bool mine;
  final bool blocked;
}

class Comment {
  const Comment({
    required this.id,
    required this.subjectKey,
    required this.body,
    required this.author,
    required this.createdAt,
    this.parentId,
    this.isSpoiler = false,
    this.pinned = false,
    this.score = 0,
    this.replyCount = 0,
    this.editedAt,
    this.mine = false,
    this.myVote = 0,
    this.badge,
    this.gifUrl,
    this.replyTo,
  });

  factory Comment.fromJson(Map<String, dynamic> json) => Comment(
    id: (json['id'] as num).toInt(),
    parentId: (json['parent_id'] as num?)?.toInt(),
    subjectKey: json['subject_key'] as String? ?? '',
    body: json['body'] as String? ?? '',
    gifUrl: json['gif_url'] as String?,
    isSpoiler: json['is_spoiler'] == true,
    pinned: json['pinned'] == true,
    score: (json['score'] as num?)?.toInt() ?? 0,
    replyCount: (json['reply_count'] as num?)?.toInt() ?? 0,
    createdAt:
        DateTime.tryParse(json['created_at'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    editedAt: DateTime.tryParse(json['edited_at'] as String? ?? ''),
    mine: json['mine'] == true,
    myVote: (json['my_vote'] as num?)?.toInt() ?? 0,
    author: CommentAuthor.fromJson(
      Map<String, dynamic>.from(json['author'] as Map? ?? const {}),
    ),
    badge: switch (json['badge']) {
      'mod' => CommentBadge.mod,
      'admin' => CommentBadge.admin,
      _ => null,
    },
    replyTo: json['reply_to'] is Map
        ? ReplyTarget.fromJson(
            Map<String, dynamic>.from(json['reply_to'] as Map),
          )
        : null,
  );

  final int id;
  final int? parentId;
  final String subjectKey;
  final String body;

  /// A KLIPY GIF link, when the comment carries one (the text may then be empty).
  final String? gifUrl;
  final bool isSpoiler;
  final bool pinned;
  final int score;
  final int replyCount;
  final DateTime createdAt;
  final DateTime? editedAt;
  final bool mine;

  /// 1 up, -1 down, 0 none.
  final int myVote;
  final CommentAuthor author;
  final CommentBadge? badge;

  /// Which earlier reply this one answers (replies to a reply stay in the same thread).
  final ReplyTarget? replyTo;

  Comment copyWith({int? score, int? myVote, int? replyCount, String? body}) =>
      Comment(
        id: id,
        parentId: parentId,
        subjectKey: subjectKey,
        body: body ?? this.body,
        isSpoiler: isSpoiler,
        pinned: pinned,
        score: score ?? this.score,
        replyCount: replyCount ?? this.replyCount,
        createdAt: createdAt,
        editedAt: editedAt,
        mine: mine,
        myVote: myVote ?? this.myVote,
        author: author,
        badge: badge,
        gifUrl: gifUrl,
        replyTo: replyTo,
      );
}

/// The comment a reply answers. [name] is null when that comment was deleted or hidden.
class ReplyTarget {
  const ReplyTarget({required this.id, this.name});

  factory ReplyTarget.fromJson(Map<String, dynamic> json) => ReplyTarget(
    id: (json['id'] as num).toInt(),
    name: json['name'] as String?,
  );

  final int id;
  final String? name;
}

/// One page of a thread (or of one comment's replies).
class CommentsPage {
  const CommentsPage({
    this.items = const [],
    this.pinned = const [],
    this.next,
    this.paused = false,
  });

  factory CommentsPage.fromJson(Map<String, dynamic> json) {
    List<Comment> list(Object? raw) => [
      for (final e in (raw as List? ?? const []))
        Comment.fromJson(Map<String, dynamic>.from(e as Map)),
    ];
    final next = json['next'];
    return CommentsPage(
      items: list(json['items']),
      pinned: list(json['pinned']),
      next: next is Map ? Map<String, dynamic>.from(next) : null,
      paused: json['paused'] == true,
    );
  }

  final List<Comment> items;
  final List<Comment> pinned;

  /// Hand this back to load the following page. Null on the last page.
  final Map<String, dynamic>? next;

  /// The kill switch is on for this thread: reading works, writing doesn't.
  final bool paused;
}

/// What this account may do right now. Drives the comment box.
class CommentsMe {
  const CommentsMe({
    this.role = 'user',
    this.verified = false,
    this.username,
    this.usernameChangesRemaining,
    this.usernameChangeAvailableAt,
    this.rulesAccepted = false,
    this.banned = false,
    this.bannedUntil,
    this.banPermanent = false,
  });

  factory CommentsMe.fromJson(Map<String, dynamic> json) => CommentsMe(
    role: json['role'] as String? ?? 'user',
    verified: json['verified'] == true,
    username: json['username'] as String?,
    usernameChangesRemaining: (json['username_changes_remaining'] as num?)
        ?.toInt(),
    usernameChangeAvailableAt: DateTime.tryParse(
      json['username_change_available_at'] as String? ?? '',
    ),
    rulesAccepted: json['rules_accepted'] == true,
    banned: json['banned'] == true,
    bannedUntil: DateTime.tryParse(json['banned_until'] as String? ?? ''),
    banPermanent: json['ban_permanent'] == true,
  );

  final String role;
  final bool verified;
  final String? username;
  final int? usernameChangesRemaining;
  final DateTime? usernameChangeAvailableAt;
  final bool rulesAccepted;
  final bool banned;
  final DateTime? bannedUntil;
  final bool banPermanent;

  bool get isStaff => role == 'mod' || role == 'admin';
  bool get isAdmin => role == 'admin';
}

/// A refusal from the server, with the short code it sent.
class CommentsException implements Exception {
  const CommentsException(this.code, {this.detail});
  final String code;
  final String? detail;

  /// What to tell the person. Never says which rule a ban was for.
  String get message => switch (code) {
    'NOT_SIGNED_IN' => 'Sign in to join the comments.',
    'NOT_VERIFIED' => 'Verify your account to comment.',
    'USERNAME_REQUIRED' => 'Pick a username to comment.',
    'RULES_NOT_ACCEPTED' => 'Accept the comment rules first.',
    'KIDS_PROFILE' => "Kids profiles can't comment.",
    'BANNED' =>
      detail == 'permanent'
          ? 'Commenting is turned off on this account.'
          : 'Commenting is paused on this account until ${_day(detail)}.',
    'COMMENTS_PAUSED' => 'An admin has paused comments for everyone for now.',
    'RATE_LIMIT' => 'Slow down a little and try again soon.',
    'DUPLICATE' => 'You already posted that.',
    'OWN_COMMENT' => "You can't vote on your own comment.",
    'BAD_GIF' => "That GIF can't be used.",
    'GIF_BUSY' => 'GIFs are busy right now. Try again in a minute.',
    'TOO_MANY_LINKS' => 'Too many links in one comment.',
    'WORD_BLOCKED' => "That comment can't be posted.",
    'BODY_LENGTH' => 'Comments are 1 to 500 characters.',
    'EDIT_WINDOW_CLOSED' => 'Comments can only be edited for 15 minutes.',
    'EDIT_LIMIT' => "You can't edit this comment again.",
    'ACCOUNT_TOO_NEW' => 'New accounts can report after 24 hours.',
    'USERNAME_INVALID' => 'Use 3 to 20 letters, numbers, dots or underscores.',
    'USERNAME_NOT_ALLOWED' => "That username isn't available.",
    'USERNAME_TAKEN' => 'Someone already has that username.',
    'USERNAME_CHANGE_LOCKED' =>
      (DateTime.tryParse(detail ?? '')?.isAfter(DateTime.now()) ?? false)
          ? 'You can change your username again on ${_day(detail)}.'
          : "You can't change your username yet.",
    'LINK_CODE_INVALID' => 'That link expired. Start again.',
    'IDENTITY_TAKEN' => 'That account is already used on another profile.',
    'OFFLINE' => 'No connection. Check your internet and try again.',
    _ => 'Something went wrong. Please try again.',
  };

  static String _day(String? iso) {
    final t = DateTime.tryParse(iso ?? '')?.toLocal();
    if (t == null) return 'later';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${t.day} ${months[t.month - 1]}';
  }

  @override
  String toString() => 'CommentsException($code)';
}
