import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import 'comments_api.dart';
import 'comments_models.dart';

/// What the whole comments feature knows about the signed-in account:
/// verified or not, username, rules, ban. One shared copy for every thread.
class CommentsAccountState {
  const CommentsAccountState({this.me, this.loading = false, this.error});
  final CommentsMe? me;
  final bool loading;
  final CommentsException? error;
}

class CommentsAccountCubit extends Cubit<CommentsAccountState> {
  CommentsAccountCubit(this._api) : super(const CommentsAccountState());
  final CommentsApi _api;
  bool _polling = false;

  Future<CommentsMe?> refresh() async {
    emit(CommentsAccountState(me: state.me, loading: true));
    try {
      final me = await _api.me();
      emit(CommentsAccountState(me: me));
      return me;
    } on CommentsException catch (e) {
      emit(CommentsAccountState(me: state.me, error: e));
      return null;
    }
  }

  Future<void> acceptRules() async {
    await _api.acceptRules();
    await refresh();
  }

  Future<String> startLink(String provider) => _api.startLink(provider);

  /// Sets the username; the server's refusal (taken, not allowed...) is rethrown.
  Future<void> setUsername(String name) async {
    await _api.setUsername(name);
    await refresh();
  }

  Future<bool> usernameFree(String name) => _api.usernameFree(name);

  /// Checks every few seconds until the account shows as verified, for as
  /// long as the one-time link lives. Returns whether it got verified.
  Future<bool> waitForVerified({
    Duration every = const Duration(seconds: 3),
    Duration upTo = const Duration(minutes: 10),
  }) async {
    if (_polling) return false;
    _polling = true;
    final stop = DateTime.now().add(upTo);
    try {
      while (DateTime.now().isBefore(stop) && !isClosed) {
        final me = await refresh();
        if (me?.verified == true) return true;
        await Future<void>.delayed(every);
      }
      return false;
    } finally {
      _polling = false;
    }
  }
}

enum CommentsStatus { loading, ready, failed }

class CommentsThreadState {
  const CommentsThreadState({
    this.status = CommentsStatus.loading,
    this.items = const [],
    this.pinned = const [],
    this.next,
    this.sort = 'top',
    this.paused = false,
    this.loadingMore = false,
    this.replies = const {},
    this.replyCursors = const {},
    this.loadingReplies = const {},
    this.error,
  });

  final CommentsStatus status;
  final List<Comment> items;
  final List<Comment> pinned;
  final Map<String, dynamic>? next;
  final String sort;
  final bool paused;
  final bool loadingMore;

  /// Loaded replies, by the id of the comment they belong to.
  final Map<int, List<Comment>> replies;

  /// A present key means the first page loaded, even when the cursor is null.
  final Map<int, Map<String, dynamic>?> replyCursors;
  final Set<int> loadingReplies;
  final CommentsException? error;

  CommentsThreadState copyWith({
    CommentsStatus? status,
    List<Comment>? items,
    List<Comment>? pinned,
    Map<String, dynamic>? next,
    bool clearNext = false,
    String? sort,
    bool? paused,
    bool? loadingMore,
    Map<int, List<Comment>>? replies,
    Map<int, Map<String, dynamic>?>? replyCursors,
    Set<int>? loadingReplies,
    CommentsException? error,
    bool clearError = false,
  }) => CommentsThreadState(
    status: status ?? this.status,
    items: items ?? this.items,
    pinned: pinned ?? this.pinned,
    next: clearNext ? null : (next ?? this.next),
    sort: sort ?? this.sort,
    paused: paused ?? this.paused,
    loadingMore: loadingMore ?? this.loadingMore,
    replies: replies ?? this.replies,
    replyCursors: replyCursors ?? this.replyCursors,
    loadingReplies: loadingReplies ?? this.loadingReplies,
    error: clearError ? null : (error ?? this.error),
  );
}

/// One thread: the comments under one episode, chapter or film.
class CommentsThreadCubit extends Cubit<CommentsThreadState> {
  CommentsThreadCubit(this._api, this.subject)
    : super(const CommentsThreadState());

  final CommentsApi _api;
  final String subject;
  int _generation = 0;

  Future<void> load() async {
    final generation = ++_generation;
    emit(
      state.copyWith(
        status: CommentsStatus.loading,
        clearError: true,
        loadingMore: false,
        loadingReplies: const {},
        replies: const {},
        replyCursors: const {},
      ),
    );
    try {
      final page = await _api.list(subject, sort: state.sort);
      if (isClosed || generation != _generation) return;
      emit(
        CommentsThreadState(
          status: CommentsStatus.ready,
          items: page.items,
          pinned: page.pinned,
          next: page.next,
          sort: state.sort,
          paused: page.paused,
        ),
      );
    } on CommentsException catch (e) {
      if (isClosed || generation != _generation) return;
      emit(state.copyWith(status: CommentsStatus.failed, error: e));
    }
  }

  Future<void> setSort(String sort) async {
    if (sort == state.sort) return;
    emit(state.copyWith(sort: sort));
    await load();
  }

  Future<void> loadMore() async {
    final after = state.next;
    if (after == null || state.loadingMore) return;
    final generation = _generation;
    emit(state.copyWith(loadingMore: true));
    try {
      final page = await _api.list(subject, sort: state.sort, after: after);
      if (isClosed || generation != _generation) return;
      emit(
        state.copyWith(
          items: [...state.items, ...page.items],
          next: page.next,
          clearNext: page.next == null,
          loadingMore: false,
        ),
      );
    } on CommentsException catch (e) {
      if (isClosed || generation != _generation) return;
      emit(state.copyWith(loadingMore: false, error: e));
    }
  }

  /// Posts and shows it at once; the server's refusal is rethrown so the
  /// comment box can explain it. [profileId] is the profile that is posting.
  Future<void> post(
    String body, {
    required String profileId,
    bool spoiler = false,
    int? parent,
    String? gifUrl,
  }) async {
    final made = await _api.post(
      subject,
      body,
      profileId: profileId,
      spoiler: spoiler,
      parent: parent,
      gifUrl: gifUrl,
    );
    if (isClosed) return;
    if (parent == null) {
      emit(state.copyWith(items: [made, ...state.items], clearError: true));
    } else {
      // answering a reply still files the new one under the top comment of the thread
      final root = made.parentId ?? parent;
      final list = [...(state.replies[root] ?? const <Comment>[]), made];
      emit(
        state.copyWith(
          replies: {...state.replies, root: list},
          items: _bump(state.items, root, 1),
          pinned: _bump(state.pinned, root, 1),
        ),
      );
    }
  }

  Future<void> loadReplies(int parent, {bool more = false}) async {
    final after = state.replyCursors[parent];
    if (state.loadingReplies.contains(parent) ||
        (more ? after == null : state.replyCursors.containsKey(parent))) {
      return;
    }
    final generation = _generation;
    emit(state.copyWith(loadingReplies: {...state.loadingReplies, parent}));
    try {
      final page = await _api.list(
        subject,
        parent: parent,
        limit: 50,
        after: after,
      );
      if (isClosed || generation != _generation) return;
      final replies =
          {
            for (final reply in state.replies[parent] ?? const <Comment>[])
              reply.id: reply,
            for (final reply in page.items) reply.id: reply,
          }.values.toList()..sort((a, b) {
            final byTime = a.createdAt.compareTo(b.createdAt);
            return byTime != 0 ? byTime : a.id.compareTo(b.id);
          });
      emit(
        state.copyWith(
          replies: {...state.replies, parent: replies},
          replyCursors: {...state.replyCursors, parent: page.next},
          loadingReplies: {...state.loadingReplies}..remove(parent),
        ),
      );
    } on CommentsException catch (e) {
      if (isClosed || generation != _generation) return;
      emit(
        state.copyWith(
          loadingReplies: {...state.loadingReplies}..remove(parent),
          error: e,
        ),
      );
    }
  }

  /// Gets ready to show the comment [id] in its thread: fetches it with its top comment, loads that thread's replies
  /// (a few pages at most, until [id] is among them). Null when the comment is not shown any more. A comment of
  /// another episode comes back as it is, with nothing loaded.
  Future<({Comment comment, Comment top})?> focus(int id) async {
    try {
      final got = await _api.get(id);
      if (got == null || isClosed) return null;
      // a comment of another episode is not in this thread: the caller sees that and can switch episode
      if (got.comment.subjectKey != subject) return got;
      final top = got.top.id;
      await loadReplies(top);
      for (var i = 0; i < 6; i++) {
        final have = state.replies[top] ?? const <Comment>[];
        if (isClosed ||
            got.comment.id == top ||
            have.any((r) => r.id == got.comment.id) ||
            state.replyCursors[top] == null) {
          break;
        }
        await loadReplies(top, more: true);
      }
      return got;
    } on CommentsException {
      return null;
    }
  }

  /// Shows the vote straight away and puts it back if the server says no.
  Future<void> vote(Comment c, int value) async {
    if (c.mine) {
      emit(state.copyWith(error: const CommentsException('OWN_COMMENT')));
      return;
    }
    final now = c.myVote == value ? 0 : value;
    final delta = now - c.myVote;
    _patch(c.id, (x) => x.copyWith(myVote: now, score: x.score + delta));
    try {
      final score = await _api.vote(c.id, now);
      if (isClosed) return;
      _patch(c.id, (x) => x.copyWith(score: score));
    } on CommentsException catch (e) {
      if (isClosed) return;
      _patch(c.id, (x) => x.copyWith(myVote: c.myVote, score: c.score));
      emit(state.copyWith(error: e));
    }
  }

  Future<void> delete(Comment c) async {
    await _api.delete(c.id);
    if (isClosed) return;
    _remove(c.id);
  }

  /// Takes a comment off the screen after a moderator hid or deleted it (the server already did the real work).
  void dropLocally(int id) => _remove(id);

  /// A report hides nothing for the reporter; the comment stays until a mod acts.
  Future<void> report(Comment c, String reason) => _api.report(c.id, reason);

  /// Blocking hides every comment from that account, now and later.
  Future<void> block(Comment c) async {
    await _api.block(c.id);
    if (isClosed) return;
    await load();
  }

  Future<CommentProfile> profile(Comment c) => _api.profile(c.id);

  Future<void> unblock(Comment c) async {
    await _api.unblock(c.id);
    if (isClosed) return;
    await load();
  }

  void clearError() => emit(state.copyWith(clearError: true));

  // ---- helpers ----
  List<Comment> _bump(List<Comment> l, int id, int by) => [
    for (final c in l)
      c.id == id ? c.copyWith(replyCount: c.replyCount + by) : c,
  ];

  void _patch(int id, Comment Function(Comment) f) {
    List<Comment> go(List<Comment> l) => [
      for (final c in l) c.id == id ? f(c) : c,
    ];
    emit(
      state.copyWith(
        items: go(state.items),
        pinned: go(state.pinned),
        replies: {for (final e in state.replies.entries) e.key: go(e.value)},
      ),
    );
  }

  void _remove(int id) {
    List<Comment> go(List<Comment> l) => [
      for (final c in l)
        if (c.id != id) c,
    ];
    // A reply that goes also lowers its parent's reply count.
    int? parent;
    for (final e in state.replies.entries) {
      if (e.value.any((c) => c.id == id)) parent = e.key;
    }
    emit(
      state.copyWith(
        items: parent == null
            ? go(state.items)
            : _bump(state.items, parent, -1),
        pinned: parent == null
            ? go(state.pinned)
            : _bump(state.pinned, parent, -1),
        replies: {for (final e in state.replies.entries) e.key: go(e.value)},
      ),
    );
  }
}
