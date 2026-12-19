import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/comments/comment_thread_tree.dart';
import 'package:watch_app/features/comments/comment_tile.dart';
import 'package:watch_app/features/comments/comments_api.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/comments_subject.dart';
import 'package:watch_app/features/comments/comments_tab.dart';
import 'package:watch_app/features/comments/moderation.dart';
import 'package:watch_app/features/comments/phone_comments_bridge.dart';

import 'comments_cubit_test.dart' show FakeApi, make;
import 'moderation_test.dart' show FakeMod;

const _user = CommentsMe(verified: true, username: 'ren', rulesAccepted: true);
const _mod = CommentsMe(
  role: 'mod',
  verified: true,
  username: 'ren',
  rulesAccepted: true,
);
const _admin = CommentsMe(
  role: 'admin',
  verified: true,
  username: 'ren',
  rulesAccepted: true,
);

Future<FakeMod> _show(WidgetTester tester, FakeApi api) async {
  final account = CommentsAccountCubit(api);
  final mod = FakeMod();
  sl.registerSingleton<CommentsApi>(api);
  sl.registerSingleton<CommentsAccountCubit>(account);
  sl.registerSingleton<ModerationApi>(mod);
  addTearDown(() async {
    await sl.unregister<CommentsApi>();
    await sl.unregister<CommentsAccountCubit>();
    await sl.unregister<ModerationApi>();
    await account.close();
  });
  tester.view.physicalSize = const Size(390, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: CommentsTab(
          target: const CommentTarget(type: ProviderType.anime, malId: 1),
          episodes: const [(number: 1, season: null)],
          showChips: false,
          profileId: 'default',
          isKids: false,
          signedIn: true,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return mod;
}

/// One top comment (id 1, by [topBadge]) with one reply (id 7) already loaded and open.
Future<FakeMod> _thread(
  WidgetTester tester,
  CommentsMe me, {
  CommentBadge? topBadge,
  CommentBadge? replyBadge,
}) async {
  final api = FakeApi(
    page: CommentsPage(items: [make(1, replies: 1, badge: topBadge)]),
    me_: me,
  )..replies = [make(7, parent: 1, badge: replyBadge)];
  final mod = await _show(tester, api);
  await tester.tap(find.text('1 reply'));
  await tester.pumpAndSettle();
  return mod;
}

Future<void> _openMenuOf(WidgetTester tester, String body) async {
  final tile = find.ancestor(
    of: find.text(body),
    matching: find.byType(CommentTile),
  );
  await tester.tap(
    find.descendant(of: tile, matching: find.byIcon(Icons.more_horiz_rounded)),
  );
  await tester.pumpAndSettle();
}

/// Lets the confirmation toast finish, so no timer is left running.
Future<void> _toastGone(WidgetTester tester) =>
    tester.pump(const Duration(seconds: 5));

void main() {
  group('a reply to a reply', () {
    test('the server answer is read, and the sheet gets it too', () {
      final c = Comment.fromJson({
        'id': 9,
        'parent_id': 1,
        'body': 'to bo',
        'created_at': '2026-12-18T08:00:00+00:00',
        'author': {'name': 'cy'},
        'reply_to': {'id': 7, 'name': 'bo'},
      });
      expect(c.replyTo!.id, 7);
      expect(c.replyTo!.name, 'bo');
      expect(commentToMap(c)['reply_to'], {'id': 7, 'name': 'bo'});
      final gone = Comment.fromJson({
        'id': 10,
        'body': 'x',
        'created_at': '2026-12-18T08:00:00+00:00',
        'author': {'name': 'cy'},
        'reply_to': {'id': 7, 'name': null},
      });
      expect(gone.replyTo!.name, isNull);
      expect(commentToMap(gone)['reply_to'], {'id': 7, 'name': null});
      expect(
        Comment.fromJson({
          'id': 11,
          'body': 'x',
          'created_at': '2026-12-18T08:00:00+00:00',
          'author': {'name': 'cy'},
        }).replyTo,
        isNull,
        reason: 'an older server or a plain comment has no reply_to',
      );
    });

    test(
      'it is filed under the top comment of the thread, not under the reply',
      () async {
        final api = FakeApi(page: CommentsPage(items: [make(1, replies: 1)]))
          ..replies = [make(7, parent: 1)]
          ..roots[7] = 1;
        final cubit = CommentsThreadCubit(api, 's');
        await cubit.load();
        await cubit.loadReplies(1);
        await cubit.post('to bo', profileId: 'default', parent: 7);
        expect(api.lastParent, 7);
        expect(cubit.state.replies[1]!.map((c) => c.id), [7, 100]);
        expect(cubit.state.replies[1]!.last.replyTo!.id, 7);
        expect(cubit.state.replies.containsKey(7), false);
        expect(cubit.state.items.first.replyCount, 2);
        await cubit.close();
      },
    );

    testWidgets(
      'every reply has a Reply button, and nothing says "Replying to"',
      (tester) async {
        final api = FakeApi(
          page: CommentsPage(items: [make(1, replies: 2)]),
          me_: _user,
        )..replies = [make(7, parent: 1), make(8, parent: 1)];
        await _show(tester, api);
        await tester.tap(find.text('2 replies'));
        await tester.pumpAndSettle();
        expect(find.text('Reply'), findsNWidgets(3));
        expect(find.textContaining('Replying to @'), findsNothing);
      },
    );

    testWidgets(
      'tapping Reply on a reply shows who you answer and posts to that reply',
      (tester) async {
        final api =
            FakeApi(
                page: CommentsPage(items: [make(1, replies: 1)]),
                me_: _user,
              )
              ..replies = [make(7, parent: 1)]
              ..roots[7] = 1;
        await _show(tester, api);
        await tester.tap(find.text('1 reply'));
        await tester.pumpAndSettle();
        final replyButtons = find.text('Reply');
        await tester.tap(replyButtons.last); // the button under the reply
        await tester.pumpAndSettle();
        expect(
          find.text('Replying to ren'),
          findsOneWidget,
          reason: 'the box above the field',
        );
        await tester.enterText(find.byType(TextField).last, 'hey bo');
        await tester.pump();
        await tester.tap(find.byIcon(Icons.send_rounded));
        await tester.pumpAndSettle();
        expect(api.lastParent, 7);
        expect(
          find.text('Replying to ren'),
          findsNothing,
          reason: 'the box clears after sending',
        );
      },
    );
  });

  group('the nested thread', () {
    ReplyTarget to(int id) => ReplyTarget(id: id, name: 'x');
    Future<List<ThreadNode>> nodes(
      List<Comment> r, {
      int? branch,
      Set<int> folded = const {},
    }) async => buildThreadNodes(r, branch: branch, folded: folded);

    test(
      'a reply sits under the reply it answers; the rest sit at the first level',
      () async {
        final n = await nodes([
          make(7, parent: 1),
          make(8, parent: 1, replyTo: to(7)),
          make(9, parent: 1),
          make(10, parent: 1, replyTo: to(8)),
          make(11, parent: 1, replyTo: to(999)), // its target is gone
        ]);
        expect(n.map((e) => (e.comment.id, e.depth)), [
          (7, 1),
          (8, 2),
          (10, 3),
          (9, 1),
          (11, 1),
        ]);
      },
    );

    test(
      'lines: which reply ends its line, and which columns run past',
      () async {
        final n = await nodes([
          make(7, parent: 1),
          make(8, parent: 1, replyTo: to(7)),
          make(9, parent: 1, replyTo: to(7)),
          make(10, parent: 1),
        ]);
        final byId = {for (final e in n) e.comment.id: e};
        expect(byId[7]!.last, false);
        expect(byId[7]!.kids, 2);
        expect(byId[8]!.last, false);
        expect(byId[9]!.last, true);
        expect(byId[10]!.last, true);
        expect(
          byId[8]!.pass,
          [0],
          reason:
              'the first-level line keeps running past its kids, 7 has a later sibling',
        );
        expect(byId[9]!.pass, [0]);
        final lone = await nodes([
          make(7, parent: 1),
          make(8, parent: 1, replyTo: to(7)),
        ]);
        expect(
          lone.last.pass,
          isEmpty,
          reason: 'the only reply ends the line, nothing runs past',
        );
      },
    );

    test(
      'deeper than three levels is cut, with a count for "Continue thread"',
      () async {
        final n = await nodes([
          make(2, parent: 1),
          make(3, parent: 1, replyTo: to(2)),
          make(4, parent: 1, replyTo: to(3)),
          make(5, parent: 1, replyTo: to(4)),
          make(6, parent: 1, replyTo: to(5)),
        ]);
        expect(n.map((e) => e.comment.id), [2, 3, 4]);
        expect(n.last.cut, 2);
        expect(n.last.kids, 0);
      },
    );

    test('a branch starts again at the first level', () async {
      final all = [
        make(2, parent: 1),
        make(3, parent: 1, replyTo: to(2)),
        make(4, parent: 1, replyTo: to(3)),
        make(5, parent: 1, replyTo: to(4)),
        make(6, parent: 1, replyTo: to(5)),
      ];
      final n = await nodes(all, branch: 4);
      expect(n.map((e) => (e.comment.id, e.depth)), [(5, 1), (6, 2)]);
    });

    test('folding hides a reply\'s replies and counts them', () async {
      final n = await nodes(
        [
          make(7, parent: 1),
          make(8, parent: 1, replyTo: to(7)),
          make(9, parent: 1, replyTo: to(8)),
        ],
        folded: {7},
      );
      expect(n.map((e) => e.comment.id), [7]);
      expect(n.single.folded, true);
      expect(n.single.foldedCount, 2);
    });

    test('a reply that answers itself cannot loop', () async {
      final n = await nodes([make(7, parent: 1, replyTo: to(7))]);
      expect(n.map((e) => e.depth), [1]);
    });

    test(
      'the shape: line under the photo, rounded elbow, ends at the last reply',
      () async {
        Future<bool Function(int, int)> draw(
          ThreadGuides g, {
          bool top = false,
        }) async {
          final rec = ui.PictureRecorder();
          ThreadLinePainter(
            g,
            const Color(0xFFFFFFFF),
            topLevel: top,
          ).paint(Canvas(rec), const Size(300, 120));
          final img = await rec.endRecording().toImage(300, 120);
          final bytes = (await img.toByteData())!;
          return (x, y) => bytes.getUint8((y * 300 + x) * 4 + 3) > 40;
        }

        final start = await draw(const ThreadGuides(own: 0), top: true);
        expect(start(33, 80), true, reason: 'runs under the top photo');
        expect(start(33, 20), false, reason: 'not through the photo itself');

        final mid = await draw(
          const ThreadGuides(elbow: 0, elbowContinues: true),
        );
        expect(mid(33, 5), true);
        expect(mid(33, 100), true, reason: 'carries on to the next sibling');
        expect(mid(33, 21), true, reason: 'no gap beside the elbow');
        expect(mid(50, 25), true, reason: 'the elbow reaches the photo');
        expect(mid(36, 22), true, reason: 'the corner is rounded');
        expect(
          mid(35, 24),
          false,
          reason: 'a square corner would be painted here',
        );

        final last = await draw(const ThreadGuides(elbow: 0));
        expect(last(33, 5), true);
        expect(last(50, 25), true);
        expect(last(33, 100), false, reason: 'the line ends at the last reply');
        expect(last(33, 22), false);

        final deep = await draw(
          const ThreadGuides(pass: [0], elbow: 1, own: 2),
        );
        expect(
          deep(33, 100),
          true,
          reason: 'the outer line runs past a nested reply',
        );
        expect(
          deep(71, 5),
          true,
          reason: 'the second column starts above its elbow',
        );
        expect(deep(90, 25), true);
        expect(
          deep(109, 80),
          true,
          reason: "the reply's own line under its photo",
        );
        expect(deep(109, 20), false);

        expect((await draw(ThreadGuides.none))(33, 60), false);
      },
    );

    testWidgets('open: lines appear; tapping a line folds the whole thread', (
      tester,
    ) async {
      final api = FakeApi(
        page: CommentsPage(items: [make(1, replies: 2), make(2)]),
        me_: _user,
      )..replies = [make(7, parent: 1), make(8, parent: 1, replyTo: to(7))];
      await _show(tester, api);
      expect(find.byKey(const ValueKey('thread-line-0')), findsNothing);
      await tester.tap(find.text('2 replies'));
      await tester.pumpAndSettle();
      expect(find.text('comment 8'), findsOneWidget);
      expect(find.byKey(const ValueKey('thread-line-0')), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('thread-line-0')).first);
      await tester.pumpAndSettle();
      expect(find.text('comment 7'), findsNothing, reason: 'folded');
      expect(
        find.text('2 replies'),
        findsOneWidget,
        reason: 'and you can open it again',
      );
    });

    testWidgets(
      'tapping the line under a reply folds just its replies, and Show brings them back',
      (tester) async {
        final api =
            FakeApi(
                page: CommentsPage(items: [make(1, replies: 3)]),
                me_: _user,
              )
              ..replies = [
                make(7, parent: 1),
                make(8, parent: 1, replyTo: to(7)),
                make(9, parent: 1),
              ];
        await _show(tester, api);
        await tester.tap(find.text('3 replies'));
        await tester.pumpAndSettle();
        expect(find.text('comment 8'), findsOneWidget);
        await tester.tap(find.byKey(const ValueKey('thread-line-1')).first);
        await tester.pumpAndSettle();
        expect(find.text('comment 8'), findsNothing);
        expect(
          find.text('comment 9'),
          findsOneWidget,
          reason: 'the rest of the thread stays',
        );
        expect(find.text('Show 1 reply'), findsOneWidget);
        await tester.tap(find.text('Show 1 reply'));
        await tester.pumpAndSettle();
        expect(find.text('comment 8'), findsOneWidget);
      },
    );

    testWidgets('Reply on a nested reply does not fold anything', (
      tester,
    ) async {
      final api = FakeApi(
        page: CommentsPage(items: [make(1, replies: 2)]),
        me_: _user,
      )..replies = [make(7, parent: 1), make(8, parent: 1, replyTo: to(7))];
      await _show(tester, api);
      await tester.tap(find.text('2 replies'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reply').last);
      await tester.pumpAndSettle();
      expect(find.text('Replying to ren'), findsOneWidget);
      expect(find.text('comment 8'), findsOneWidget);
    });

    testWidgets('Continue thread opens the deep branch on its own screen', (
      tester,
    ) async {
      final api =
          FakeApi(
              page: CommentsPage(items: [make(1, replies: 5)]),
              me_: _user,
            )
            ..replies = [
              make(2, parent: 1),
              make(3, parent: 1, replyTo: to(2)),
              make(4, parent: 1, replyTo: to(3)),
              make(5, parent: 1, replyTo: to(4)),
              make(6, parent: 1, replyTo: to(5)),
            ];
      await _show(tester, api);
      await tester.tap(find.text('5 replies'));
      await tester.pumpAndSettle();
      expect(
        find.text('comment 5'),
        findsNothing,
        reason: 'too deep to draw inline',
      );
      expect(find.text('Continue thread →'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('continue-4')));
      await tester.pumpAndSettle();
      expect(find.text("ren's thread"), findsOneWidget);
      expect(
        find.text('comment 4'),
        findsOneWidget,
        reason: 'the branch starts at the cut comment',
      );
      expect(find.text('comment 5'), findsOneWidget);
      expect(find.text('comment 6'), findsOneWidget);
      expect(find.text('comment 2'), findsNothing);
    });
  });

  group('moderator tools in the ⋯ menu', () {
    testWidgets('a normal user sees Copy and Report only', (tester) async {
      await _thread(tester, _user);
      await _openMenuOf(tester, 'comment 7');
      expect(find.text('Report'), findsOneWidget);
      expect(find.text('Hide comment'), findsNothing);
      expect(find.text('Delete comment'), findsNothing);
      expect(find.text('Ban this user…'), findsNothing);
    });

    testWidgets(
      'a mod can hide, delete and ban, and the comment leaves the screen',
      (tester) async {
        final mod = await _thread(tester, _mod);
        await _openMenuOf(tester, 'comment 7');
        expect(find.text('Hide comment'), findsOneWidget);
        expect(find.text('Delete comment'), findsOneWidget);
        expect(find.text('Ban this user…'), findsOneWidget);
        await tester.tap(find.text('Hide comment'));
        await tester.pumpAndSettle();
        expect(mod.calls, ['hide7']);
        await _toastGone(tester);
        expect(find.text('comment 7'), findsNothing);
      },
    );

    testWidgets(
      'delete as a mod calls the mod delete and removes the comment',
      (tester) async {
        final mod = await _thread(tester, _mod);
        await _openMenuOf(tester, 'comment 7');
        await tester.tap(find.text('Delete comment'));
        await tester.pumpAndSettle();
        expect(mod.calls, ['delete7']);
        await _toastGone(tester);
        expect(find.text('comment 7'), findsNothing);
      },
    );

    testWidgets(
      'a mod is not offered a ban on another mod or an admin, an admin may ban a mod',
      (tester) async {
        await _thread(tester, _mod, replyBadge: CommentBadge.mod);
        await _openMenuOf(tester, 'comment 7');
        expect(find.text('Hide comment'), findsOneWidget);
        expect(
          find.text('Ban this user…'),
          findsNothing,
          reason: 'the server would refuse it',
        );
      },
    );

    testWidgets('an admin can ban a mod but not another admin', (tester) async {
      await _thread(tester, _admin, replyBadge: CommentBadge.mod);
      await _openMenuOf(tester, 'comment 7');
      expect(find.text('Ban this user…'), findsOneWidget);
      await tester.tapAt(const Offset(5, 5)); // close the menu
      await tester.pumpAndSettle();
    });

    testWidgets('an admin is not offered a ban on another admin', (
      tester,
    ) async {
      await _thread(tester, _admin, replyBadge: CommentBadge.admin);
      await _openMenuOf(tester, 'comment 7');
      expect(find.text('Ban this user…'), findsNothing);
    });

    testWidgets('your own comment keeps Delete and shows no staff tools', (
      tester,
    ) async {
      final api = FakeApi(
        page: CommentsPage(items: [make(1, mine: true)]),
        me_: _mod,
      );
      await _show(tester, api);
      await _openMenuOf(tester, 'comment 1');
      expect(find.text('Delete'), findsOneWidget);
      expect(find.text('Hide comment'), findsNothing);
    });

    testWidgets(
      'when the server refuses, the comment stays and a message shows',
      (tester) async {
        final mod = await _thread(tester, _mod);
        mod.fail = true;
        await _openMenuOf(tester, 'comment 7');
        await tester.tap(find.text('Hide comment'));
        await tester.pumpAndSettle();
        expect(find.text('comment 7'), findsOneWidget);
        await _toastGone(tester);
      },
    );
  });

  group('the Android sheet bridge', () {
    late FakeApi api;
    late FakeMod mod;
    late PhoneCommentsBridge bridge;
    const ctx = PhoneCommentsContext(
      malId: 1,
      tmdbId: null,
      imdbId: null,
      isMovie: false,
      number: 1,
      season: null,
      profileId: 'default',
      isKids: false,
      signedIn: true,
    );
    setUp(() {
      api = FakeApi(me_: _mod);
      mod = FakeMod();
      bridge = PhoneCommentsBridge(
        api: api,
        account: CommentsAccountCubit(api),
        moderation: mod,
      );
    });

    test(
      'modHide, modDelete and modBan reach the moderation API (0 days = forever)',
      () async {
        expect(
          (await bridge.handle({'op': 'modHide', 'id': 5}, ctx))['ok'],
          true,
        );
        expect(
          (await bridge.handle({'op': 'modDelete', 'id': 6}, ctx))['ok'],
          true,
        );
        expect(
          (await bridge.handle({
            'op': 'modBan',
            'id': 7,
            'days': 7,
          }, ctx))['ok'],
          true,
        );
        expect(
          (await bridge.handle({
            'op': 'modBan',
            'id': 8,
            'days': 0,
          }, ctx))['ok'],
          true,
        );
        expect(mod.calls, ['hide5', 'delete6', 'ban7:7', 'ban8:null']);
      },
    );

    test('a refusal from the server is passed on with its code', () async {
      mod.fail = true;
      final r = await bridge.handle({'op': 'modHide', 'id': 5}, ctx);
      expect(r['ok'], false);
      expect(r['code'], 'NOT_ALLOWED');
    });

    test('without a moderation API the op is refused, not crashed', () async {
      final bare = PhoneCommentsBridge(
        api: api,
        account: CommentsAccountCubit(api),
      );
      final r = await bare.handle({'op': 'modHide', 'id': 5}, ctx);
      expect(r['ok'], false);
      expect(r['code'], 'NOT_ALLOWED');
    });
  });
}
