import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/comments/comments_api.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/comments_subject.dart';
import 'package:watch_app/features/comments/comments_tab.dart';

Comment make(
  int id, {
  int score = 0,
  int myVote = 0,
  int replies = 0,
  int? parent,
  bool mine = false,
  ReplyTarget? replyTo,
  CommentBadge? badge,
  String subject = 'mal:1:ep:1',
}) => Comment(
  id: id,
  parentId: parent,
  subjectKey: subject,
  body: 'comment $id',
  author: const CommentAuthor(name: 'ren'),
  createdAt: DateTime(2026),
  score: score,
  myVote: myVote,
  mine: mine,
  replyCount: replies,
  replyTo: replyTo,
  badge: badge,
);

class FakeApi implements CommentsApi {
  FakeApi({this.page = const CommentsPage(), this.me_ = const CommentsMe()});
  CommentsPage page;
  Future<CommentsPage>? pendingPage;
  CommentsMe me_;
  CommentsException? failNext;
  final calls = <String>[];
  int nextId = 100;
  List<Comment> replies = [];

  /// What the server would answer for a reply to a reply: the thread's top comment (id of the reply -> top id).
  final roots = <int, int>{};
  int? lastParent;
  Map<String, dynamic>? replyNext;
  Map<String, dynamic>? lastAfter;

  T _go<T>(String name, T Function() f) {
    calls.add(name);
    final e = failNext;
    if (e != null) {
      failNext = null;
      throw e;
    }
    return f();
  }

  @override
  Future<CommentsMe> me() async => _go('me', () => me_);
  @override
  Future<void> acceptRules() async => _go('rules', () {
    me_ = const CommentsMe(
      verified: true,
      username: 'ren',
      rulesAccepted: true,
    );
  });
  @override
  Future<String> startLink(String provider) async =>
      _go('start:$provider', () => 'code');
  @override
  Future<String> setUsername(String name) async => _go('username', () => name);
  Set<String> takenNames = {};
  @override
  Future<bool> usernameFree(String name) async =>
      !takenNames.contains(name.toLowerCase());
  @override
  Future<CommentsPage> list(
    String subject, {
    String sort = 'top',
    int? parent,
    int limit = 20,
    Map<String, dynamic>? after,
  }) async {
    lastAfter = after;
    final pending = pendingPage;
    if (pending != null) return pending;
    return _go(
      'list:$sort:${parent ?? '-'}:${after != null}',
      () =>
          parent != null ? CommentsPage(items: replies, next: replyNext) : page,
    );
  }

  @override
  Future<Map<String, int>> counts(String show) async =>
      _go('counts', () => {'mal:1:ep:1': 2});
  @override
  Future<Comment> post(
    String subject,
    String body, {
    required String profileId,
    bool spoiler = false,
    int? parent,
    String? gifUrl,
  }) async => _go('post', () {
    lastParent = parent;
    final root = roots[parent] ?? parent;
    return make(
      nextId++,
      parent: root,
      replyTo: root != parent && parent != null
          ? ReplyTarget(id: parent, name: 'bo')
          : null,
    );
  });
  @override
  Future<Comment> edit(int id, String body) async =>
      _go('edit', () => make(id));
  @override
  Future<void> delete(int id) async => _go('delete', () {});
  @override
  Future<int> vote(int id, int value) async => _go('vote', () => value);
  @override
  Future<void> report(int id, String reason) async => _go('report', () {});
  @override
  Future<void> block(int id) async => _go('block', () {});
  @override
  Future<void> unblock(int id) async => _go('unblock', () {});
  @override
  Future<CommentProfile> profile(int id) async =>
      const CommentProfile(author: CommentAuthor(name: 'ren'));

  /// What `get` answers (null: the comment is not shown any more).
  ({Comment comment, Comment top})? found;
  @override
  Future<({Comment comment, Comment top})?> get(int id) async =>
      _go('get', () => found);
}

void main() {
  testWidgets('voting on your own comment shows a toast without a request', (
    tester,
  ) async {
    final api = FakeApi(page: CommentsPage(items: [make(1, mine: true)]));
    final account = CommentsAccountCubit(api);
    sl.registerSingleton<CommentsApi>(api);
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<CommentsApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CommentsTab(
            target: CommentTarget(type: ProviderType.anime, malId: 1),
            episodes: [(number: 1, season: null)],
            profileId: 'default',
            isKids: false,
            signedIn: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Upvote'));
    await tester.pumpAndSettle();

    expect(find.text("You can't vote on your own comment."), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);
    expect(api.calls, isNot(contains('vote')));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('a notification opens the exact reply on its own screen', (
    tester,
  ) async {
    final reply = make(2, parent: 1);
    final api = FakeApi(page: CommentsPage(items: [make(1, replies: 1)]))
      ..replies = [reply]
      ..found = (comment: reply, top: make(1, replies: 1));
    final account = CommentsAccountCubit(api);
    sl.registerSingleton<CommentsApi>(api);
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<CommentsApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CommentsTab(
            target: CommentTarget(type: ProviderType.anime, malId: 1),
            episodes: [(number: 1, season: null)],
            profileId: 'default',
            isKids: false,
            signedIn: true,
            focusCommentId: 2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text("ren's thread"), findsOneWidget);
    expect(find.text('comment 1'), findsWidgets);
    expect(find.text('comment 2'), findsOneWidget);
    expect(api.calls, containsAllInOrder(['get', 'list:top:1:false']));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a comment of another episode switches the tab to it first', (
    tester,
  ) async {
    final reply = make(2, parent: 1, subject: 'mal:1:ep:2');
    final api = FakeApi(page: CommentsPage(items: [make(1, replies: 1)]))
      ..replies = [reply]
      ..found = (
        comment: reply,
        top: make(1, replies: 1, subject: 'mal:1:ep:2'),
      );
    final account = CommentsAccountCubit(api);
    sl.registerSingleton<CommentsApi>(api);
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<CommentsApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CommentsTab(
            target: CommentTarget(type: ProviderType.anime, malId: 1),
            episodes: [(number: 1, season: null), (number: 2, season: null)],
            profileId: 'default',
            isKids: false,
            signedIn: true,
            focusCommentId: 2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("ren's thread"), findsOneWidget);
    expect(find.text('comment 2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a comment that is gone opens nothing extra', (tester) async {
    final api = FakeApi(page: CommentsPage(items: [make(1)]));
    final account = CommentsAccountCubit(api);
    sl.registerSingleton<CommentsApi>(api);
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<CommentsApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CommentsTab(
            target: CommentTarget(type: ProviderType.anime, malId: 1),
            episodes: [(number: 1, season: null)],
            profileId: 'default',
            isKids: false,
            signedIn: true,
            focusCommentId: 9,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text("ren's thread"), findsNothing);
    expect(find.text('comment 1'), findsOneWidget);
  });

  group('thread', () {
    for (final fails in [false, true]) {
      test(
        'ignores a ${fails ? 'failed' : 'successful'} response after close',
        () async {
          final page = Completer<CommentsPage>();
          final api = FakeApi()..pendingPage = page.future;
          final thread = CommentsThreadCubit(api, 'mal:1:ep:1');
          final request = thread.load();

          await thread.close();
          if (fails) {
            page.completeError(const CommentsException('OFFLINE'));
          } else {
            page.complete(CommentsPage(items: [make(1)]));
          }
          await request;
        },
      );
    }

    test('loads a page, then the next one, and sort reloads', () async {
      final api = FakeApi(
        page: CommentsPage(items: [make(1), make(2)], next: {'id': 2}),
      );
      final c = CommentsThreadCubit(api, 'mal:1:ep:1');
      await c.load();
      expect(c.state.status, CommentsStatus.ready);
      expect(c.state.items.map((e) => e.id), [1, 2]);
      api.page = const CommentsPage();
      await c.loadMore();
      expect(api.calls.last, 'list:top:-:true');
      expect(c.state.next, isNull);
      await c.setSort('new');
      expect(api.calls.last, 'list:new:-:false');
    });

    test('a failed load says so and keeps the code', () async {
      final api = FakeApi()..failNext = const CommentsException('OFFLINE');
      final c = CommentsThreadCubit(api, 'mal:1:ep:1');
      await c.load();
      expect(c.state.status, CommentsStatus.failed);
      expect(c.state.error!.code, 'OFFLINE');
      expect(c.state.error!.message, contains('connection'));
    });

    test(
      'a vote shows at once, switches cleanly and rolls back on refusal',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1, score: 3)]));
        final c = CommentsThreadCubit(api, 's');
        await c.load();
        await c.vote(c.state.items.first, 1);
        expect(
          (c.state.items.first.myVote, c.state.items.first.score),
          (1, 1),
        ); // server score wins
        await c.vote(c.state.items.first, 1); // again takes it back
        expect(c.state.items.first.myVote, 0);
        api.failNext = const CommentsException('NOT_VERIFIED');
        final before = c.state.items.first;
        await c.vote(before, -1);
        expect(
          (c.state.items.first.myVote, c.state.items.first.score),
          (before.myVote, before.score),
        );
        expect(c.state.error!.code, 'NOT_VERIFIED');
      },
    );

    test(
      'posting puts the comment first; a refusal is rethrown for the box',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1)]));
        final c = CommentsThreadCubit(api, 's');
        await c.load();
        await c.post('hi', profileId: 'default');
        expect(c.state.items.first.id, 100);
        api.failNext = const CommentsException('RATE_LIMIT');
        await expectLater(
          c.post('again', profileId: 'default'),
          throwsA(isA<CommentsException>()),
        );
        expect(c.state.items.length, 2);
      },
    );

    test(
      'replies load, count up when you reply and down when one is deleted',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1, replies: 1)]))
          ..replies = [make(7, parent: 1)];
        final c = CommentsThreadCubit(api, 's');
        await c.load();
        await c.loadReplies(1);
        expect(c.state.replies[1]!.single.id, 7);
        await c.post('reply', profileId: 'default', parent: 1);
        expect(c.state.replies[1]!.length, 2);
        expect(c.state.items.first.replyCount, 2);
        await c.delete(c.state.replies[1]!.first);
        expect(c.state.replies[1]!.length, 1);
        expect(c.state.items.first.replyCount, 1);
      },
    );

    test(
      'loads more than 50 replies and preserves the cursor on failure',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1, replies: 51)]))
          ..replies = [for (var id = 2; id <= 51; id++) make(id, parent: 1)]
          ..replyNext = {'id': 51};
        final cubit = CommentsThreadCubit(api, 's');
        addTearDown(cubit.close);
        await cubit.load();
        await cubit.loadReplies(1);
        expect(cubit.state.replies[1], hasLength(50));

        api.failNext = const CommentsException('OFFLINE');
        await cubit.loadReplies(1, more: true);
        expect(cubit.state.replyCursors[1], {'id': 51});
        expect(cubit.state.replies[1], hasLength(50));

        await cubit.post('My reply', profileId: 'default', parent: 1);
        api.replies = [make(52, parent: 1)];
        api.replyNext = null;
        await cubit.loadReplies(1, more: true);
        expect(api.lastAfter, {'id': 51});
        expect(cubit.state.replies[1]!.map((reply) => reply.id), [
          for (var id = 2; id <= 52; id++) id,
          100,
        ]);
        expect(cubit.state.replyCursors[1], isNull);
        final calls = api.calls.length;
        await cubit.loadReplies(1, more: true);
        expect(api.calls, hasLength(calls));
      },
    );

    test(
      'focus fetches the comment with its thread and loads the replies',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1, replies: 2)]))
          ..replies = [make(2, parent: 1), make(3, parent: 1)];
        api.found = (comment: make(3, parent: 1), top: make(1, replies: 2));
        final c = CommentsThreadCubit(api, 'mal:1:ep:1');
        await c.load();
        api.calls.clear();
        final got = await c.focus(3);
        expect(got!.comment.id, 3);
        expect(c.state.replies[1]!.map((r) => r.id), [2, 3]);
        expect(api.calls, ['get', 'list:top:1:false']);
      },
    );

    test('focus gives up on a very long thread after a few pages', () async {
      final api = FakeApi(page: CommentsPage(items: [make(1, replies: 90)]))
        ..replies = [make(2, parent: 1)]
        ..replyNext = {'id': 2};
      api.found = (comment: make(99, parent: 1), top: make(1, replies: 90));
      final c = CommentsThreadCubit(api, 'mal:1:ep:1');
      await c.load();
      api.calls.clear();
      expect(await c.focus(99), isNotNull);
      expect(api.calls.where((x) => x.startsWith('list')), hasLength(7));
    });

    test(
      'focus hands back a comment of another episode and loads nothing',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1)]));
        api.found = (
          comment: make(7, subject: 'mal:1:ep:9'),
          top: make(7, subject: 'mal:1:ep:9'),
        );
        final c = CommentsThreadCubit(api, 'mal:1:ep:1');
        await c.load();
        api.calls.clear();
        final got = await c.focus(7);
        expect(got!.comment.subjectKey, 'mal:1:ep:9');
        expect(api.calls, ['get']);
      },
    );

    test('focus gives null for a comment that is not shown', () async {
      final api = FakeApi(page: CommentsPage(items: [make(1)]));
      final c = CommentsThreadCubit(api, 'mal:1:ep:1');
      await c.load();
      expect(await c.focus(5), isNull);
      api.failNext = const CommentsException('NETWORK');
      expect(await c.focus(5), isNull);
    });

    test('delete drops a comment, block reloads the thread', () async {
      final api = FakeApi(page: CommentsPage(items: [make(1), make(2)]));
      final c = CommentsThreadCubit(api, 's');
      await c.load();
      await c.delete(c.state.items.first);
      expect(c.state.items.map((e) => e.id), [2]);
      api.calls.clear();
      await c.block(c.state.items.first);
      expect(api.calls, ['block', 'list:top:-:false']);
    });
  });

  group('account', () {
    test('refresh reads what the account may do', () async {
      final api = FakeApi(
        me_: const CommentsMe(verified: true, username: 'ren'),
      );
      final c = CommentsAccountCubit(api);
      final me = await c.refresh();
      expect(me!.verified, isTrue);
      expect(c.state.me!.username, 'ren');
    });

    test(
      'waiting for verification stops as soon as the account is verified',
      () async {
        final api = FakeApi();
        final c = CommentsAccountCubit(api);
        Future<void>.delayed(
          const Duration(milliseconds: 30),
          () => api.me_ = const CommentsMe(verified: true),
        );
        final ok = await c.waitForVerified(
          every: const Duration(milliseconds: 10),
          upTo: const Duration(seconds: 2),
        );
        expect(ok, isTrue);
      },
    );

    test('waiting gives up after the time is up', () async {
      final c = CommentsAccountCubit(FakeApi());
      expect(
        await c.waitForVerified(
          every: const Duration(milliseconds: 5),
          upTo: const Duration(milliseconds: 40),
        ),
        isFalse,
      );
    });
  });

  group('thread keys', () {
    test('anime, manga, tv and film keys never use the source', () {
      const anime = CommentTarget(type: ProviderType.anime, malId: 21);
      expect(anime.showKey, 'mal:21');
      expect(anime.subject(number: 5), 'mal:21:ep:5');
      expect(anime.subject(number: 5.0), 'mal:21:ep:5');
      const manga = CommentTarget(type: ProviderType.manga, malId: 44);
      expect(manga.subject(number: 12.5), 'mal:44:ch:12.5');
      const novel = CommentTarget(type: ProviderType.novel, malId: 9);
      expect(novel.subject(number: 3), 'mal:9:ch:3');
      const tv = CommentTarget(type: ProviderType.movie, tmdbId: 1399);
      expect(tv.showKey, 'tmdb:tv:1399');
      expect(tv.subject(number: 2, season: 1), 'tmdb:tv:1399:s1e2');
      expect(tv.subject(number: 2), 'tmdb:tv:1399:s1e2');
      const film = CommentTarget(
        type: ProviderType.movie,
        tmdbId: 550,
        isFilm: true,
      );
      expect(film.showKey, 'tmdb:movie:550');
      expect(film.subject(), 'tmdb:movie:550');
    });

    test('an anime film with a MAL id has one thread, episode 1', () {
      const film = CommentTarget(
        type: ProviderType.anime,
        malId: 4835,
        isFilm: true,
      );
      expect(film.subject(), 'mal:4835:ep:1');
      expect(film.showKey, 'mal:4835');
    });

    test('no id means no comments, and bad numbers never make a key', () {
      const none = CommentTarget(type: ProviderType.anime);
      expect(none.showKey, isNull);
      expect(none.subject(number: 1), isNull);
      const anime = CommentTarget(type: ProviderType.anime, malId: 1);
      expect(anime.subject(), isNull);
      expect(anime.subject(number: -1), isNull);
      expect(anime.subject(number: double.nan), isNull);
      const manga = CommentTarget(type: ProviderType.manga, tmdbId: 5);
      expect(manga.showKey, isNull);
      // a decimal TV episode has no thread
      expect(
        const CommentTarget(
          type: ProviderType.movie,
          tmdbId: 5,
        ).subject(number: 1.5),
        isNull,
      );
    });

    test('tags read EP 5 / CH 12.5 / S1 E2', () {
      expect(CommentTarget.tag('mal:1:ep:5'), 'EP 5');
      expect(CommentTarget.tag('mal:1:ch:12.5'), 'CH 12.5');
      expect(CommentTarget.tag('tmdb:tv:9:s2e3'), 'S2 E3');
      expect(CommentTarget.tag('tmdb:movie:9'), isNull);
    });
  });

  group('models', () {
    test(
      'a comment page reads the server JSON, badges and deleted authors',
      () {
        final page = CommentsPage.fromJson({
          'paused': true,
          'next': {'id': 5, 't': 'x'},
          'pinned': [
            {
              'id': 1,
              'subject_key': 's',
              'body': 'b',
              'badge': 'admin',
              'author': {'name': 'boss'},
              'created_at': '2026-12-16T10:00:00+00:00',
            },
          ],
          'items': [
            {
              'id': 2,
              'subject_key': 's',
              'body': 'c',
              'score': 4,
              'my_vote': 1,
              'mine': true,
              'author': {},
              'created_at': 'junk',
            },
          ],
        });
        expect(page.paused, isTrue);
        expect(page.next!['id'], 5);
        expect(page.pinned.single.badge, CommentBadge.admin);
        expect(page.items.single.author.name, '[deleted user]');
        expect(page.items.single.mine, isTrue);
        expect(page.items.single.createdAt.year, 1970);
      },
    );

    test(
      'every server refusal has a plain sentence and bans never name a rule',
      () {
        for (final code in [
          'NOT_VERIFIED',
          'USERNAME_REQUIRED',
          'RULES_NOT_ACCEPTED',
          'KIDS_PROFILE',
          'COMMENTS_PAUSED',
          'RATE_LIMIT',
          'DUPLICATE',
          'TOO_MANY_LINKS',
          'WORD_BLOCKED',
          'BODY_LENGTH',
          'USERNAME_TAKEN',
          'LINK_CODE_INVALID',
          'OFFLINE',
        ]) {
          expect(
            CommentsException(code).message,
            isNot(contains('went wrong')),
            reason: code,
          );
        }
        expect(
          const CommentsException('SOMETHING_NEW').message,
          contains('went wrong'),
        );
        expect(
          const CommentsException('BANNED', detail: 'permanent').message,
          contains('turned off'),
        );
        expect(
          const CommentsException(
            'BANNED',
            detail: '2026-12-31T00:00:00+00:00',
          ).message,
          contains('Dec'),
        );
      },
    );
  });
}
