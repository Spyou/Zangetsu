import 'package:supabase_flutter/supabase_flutter.dart'
    show PostgrestClient, PostgrestException;

import 'comments_models.dart';

/// The calls the app makes to the comments server (`sync_api.comments_*`).
/// The server checks everything; the app only shows or hides buttons.
abstract interface class CommentsApi {
  Future<CommentsMe> me();
  Future<void> acceptRules();

  /// A one-time code for the Discord / Telegram verification.
  Future<String> startLink(String provider);
  Future<String> setUsername(String name);

  /// Whether nobody else has [name] (case-insensitive). Checked while typing.
  Future<bool> usernameFree(String name);

  Future<CommentsPage> list(
    String subject, {
    String sort,
    int? parent,
    int limit,
    Map<String, dynamic>? after,
  });

  /// Comment count per thread for one show (`mal:1`, `tmdb:tv:5`).
  Future<Map<String, int>> counts(String show);

  Future<Comment> post(
    String subject,
    String body, {
    required String profileId,
    bool spoiler,
    int? parent,
    String? gifUrl,
  });
  Future<Comment> edit(int id, String body);
  Future<void> delete(int id);

  /// 1 up, -1 down, 0 take the vote back. Returns the new score.
  Future<int> vote(int id, int value);
  Future<void> report(int id, String reason);
  Future<void> block(int id);
  Future<void> unblock(int id);
  Future<CommentProfile> profile(int id);

  /// One comment and the top comment of its thread, for opening the exact reply a notification points at.
  /// Null when it is not shown any more (hidden, deleted, by someone you blocked).
  Future<({Comment comment, Comment top})?> get(int id);
}

class PostgrestCommentsApi implements CommentsApi {
  PostgrestCommentsApi(this._client, this._accessToken, {this.refreshToken});
  final PostgrestClient _client;
  final String? Function() _accessToken;
  final Future<String?> Function()? refreshToken;

  Future<Object?> _rpc(String fn, [Map<String, dynamic>? params]) =>
      commentsRpc(_client, _accessToken, fn, params, refreshToken);

  Map<String, dynamic> _map(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  @override
  Future<CommentsMe> me() async =>
      CommentsMe.fromJson(_map(await _rpc('comments_me')));

  @override
  Future<void> acceptRules() async {
    await _rpc('comments_accept_rules');
  }

  @override
  Future<String> startLink(String provider) async =>
      (await _rpc('comments_start_link', {'p_provider': provider})) as String;

  @override
  Future<String> setUsername(String name) async =>
      _map(await _rpc('comments_set_username', {'p_name': name}))['username']
          as String? ??
      name;

  @override
  Future<bool> usernameFree(String name) async =>
      (await _rpc('comments_username_free', {'p_name': name})) == true;

  @override
  Future<CommentsPage> list(
    String subject, {
    String sort = 'top',
    int? parent,
    int limit = 20,
    Map<String, dynamic>? after,
  }) async => CommentsPage.fromJson(
    _map(
      await _rpc('comments_list', {
        'p_subject': subject,
        'p_sort': sort,
        'p_parent': parent,
        'p_limit': limit,
        'p_after': after,
      }),
    ),
  );

  @override
  Future<Map<String, int>> counts(String show) async => {
    for (final e in _map(
      await _rpc('comments_counts', {'p_show': show}),
    ).entries)
      e.key: (e.value as num).toInt(),
  };

  @override
  Future<Comment> post(
    String subject,
    String body, {
    required String profileId,
    bool spoiler = false,
    int? parent,
    String? gifUrl,
  }) async => Comment.fromJson(
    _map(
      await _rpc('comments_post', {
        'p_subject': subject,
        'p_body': body,
        'p_profile_id': profileId,
        'p_spoiler': spoiler,
        'p_parent': parent,
        // only sent when there is one, so an older server keeps working
        'p_gif_url': ?gifUrl,
      }),
    ),
  );

  @override
  Future<Comment> edit(int id, String body) async => Comment.fromJson(
    _map(await _rpc('comments_edit', {'p_id': id, 'p_body': body})),
  );

  @override
  Future<void> delete(int id) async {
    await _rpc('comments_delete', {'p_id': id});
  }

  @override
  Future<int> vote(int id, int value) async =>
      (_map(
                await _rpc('comments_vote', {'p_id': id, 'p_value': value}),
              )['score']
              as num?)
          ?.toInt() ??
      0;

  @override
  Future<void> report(int id, String reason) async {
    await _rpc('comments_report', {'p_id': id, 'p_reason': reason});
  }

  @override
  Future<void> block(int id) async {
    await _rpc('comments_block', {'p_id': id});
  }

  @override
  Future<void> unblock(int id) async {
    await _rpc('comments_unblock', {'p_id': id});
  }

  @override
  Future<({Comment comment, Comment top})?> get(int id) async {
    final j = await _rpc('comments_get', {'p_id': id});
    if (j is! Map) return null;
    return (
      comment: Comment.fromJson(Map<String, dynamic>.from(j['comment'] as Map)),
      top: Comment.fromJson(Map<String, dynamic>.from(j['top'] as Map)),
    );
  }

  @override
  Future<CommentProfile> profile(int id) async => CommentProfile.fromJson(
    _map(await _rpc('comments_profile', {'p_id': id})),
  );
}

/// One call to the comments server. Turns the server's short refusal codes
/// into [CommentsException]; never puts parameters or bodies in an error.
///
/// A token that expired while the app sat idle is refreshed once and the call
/// retried, so a long-closed app doesn't say "sign in" to a signed-in person.
Future<Object?> commentsRpc(
  PostgrestClient client,
  String? Function() accessToken,
  String fn, [
  Map<String, dynamic>? params,
  Future<String?> Function()? refresh,
]) async {
  Future<Object?> once(String? token) async {
    if (token == null || token.isEmpty) {
      throw const CommentsException('NOT_SIGNED_IN');
    }
    try {
      return await client
          .setAuth(token)
          .rpc(fn, params: params)
          .timeout(const Duration(seconds: 15));
    } on PostgrestException catch (e) {
      final expired = e.code == 'PGRST301' || e.code == 'PGRST303';
      if (expired) throw const _Expired();
      final code = (e.code ?? '').startsWith('PT') ? e.message : 'ERROR';
      throw CommentsException(code, detail: e.details?.toString());
    } on CommentsException {
      rethrow;
    } catch (_) {
      throw const CommentsException('OFFLINE');
    }
  }

  try {
    try {
      return await once(accessToken());
    } on _Expired {
      final fresh = refresh == null ? null : await _safeRefresh(refresh);
      if (fresh == null) throw const CommentsException('NOT_SIGNED_IN');
      return await once(fresh);
    }
  } on _Expired {
    throw const CommentsException('NOT_SIGNED_IN');
  }
}

class _Expired implements Exception {
  const _Expired();
}

Future<String?> _safeRefresh(Future<String?> Function() refresh) async {
  try {
    return await refresh().timeout(const Duration(seconds: 15));
  } catch (_) {
    return null;
  }
}
