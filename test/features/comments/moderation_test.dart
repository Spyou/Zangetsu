import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/moderation.dart';

import 'comments_cubit_test.dart' show FakeApi;

ModItem item(int id) => ModItem.fromJson({
  'id': id,
  'subject_key': 'mal:1:ep:1',
  'body': 'x',
  'author': {'name': 'a'},
  'created_at': '2026-12-16T10:00:00+00:00',
  'status': 'hidden',
  'report_count': 3,
  'account_ref': 'acct',
  'reasons': {'spam': 2, 'abuse': 1},
});

class FakeMod implements ModerationApi {
  final calls = <String>[];
  bool fail = false;
  final queueCursors = <int?>[];
  void _c(String s) {
    if (fail) throw const CommentsException('NOT_ALLOWED');
    calls.add(s);
  }

  @override
  Future<ModerationPage> queue(String kind, {int? after}) async {
    queueCursors.add(after);
    if (after == null) return (items: [item(1), item(2)], next: 2);
    if (fail) throw const CommentsException('OFFLINE');
    return (items: [item(3)], next: null);
  }

  @override
  Future<List<BannedAccount>> banned() async => [
    const BannedAccount(ref: 'a', permanent: true),
    const BannedAccount(ref: 'b', permanent: false),
  ];
  @override
  Future<ModCounts> counts() async =>
      const ModCounts(reports: 2, review: 5, hidden: 1, banned: 2);

  @override
  Future<ModLogPage> log({int? after}) async {
    return (
      items: [
        ModLogEntry(
          id: 2,
          at: DateTime.now(),
          action: 'delete',
          actor: 'svoer',
          commentAuthor: 'SunGodNika',
          body: 'nah Andrew',
        ),
        ModLogEntry(
          id: 1,
          at: DateTime.now(),
          action: 'set_role',
          actor: 'KBOT09',
          account: 'Bakugo',
          note: 'mod',
        ),
      ],
      next: null,
    );
  }

  @override
  Future<void> hide(int id) async => _c('hide$id');
  @override
  Future<void> restore(int id) async => _c('restore$id');
  @override
  Future<void> dismiss(int id) async => _c('dismiss$id');
  @override
  Future<void> delete(int id) async => _c('delete$id');
  @override
  Future<void> pin(int id, bool on) async => _c('pin$id');
  @override
  Future<void> ban(int id, int? days) async => _c('ban$id:$days');
  @override
  Future<void> unban(String r) async => _c('unban$r');
}

void main() {
  test('queue items carry report counts, reasons and hidden state', () {
    final i = item(5);
    expect((i.hidden, i.reportCount, i.reasons['spam']), (true, 3, 2));
  });

  test('why says it in one plain line', () {
    ModItem with_(Map<String, dynamic> extra) => ModItem.fromJson({
      'id': 1,
      'subject_key': 'mal:1:ep:1',
      'body': 'x',
      'author': {'name': 'a'},
      'created_at': '2026-12-16T10:00:00+00:00',
      'account_ref': 'a',
      ...extra,
    });
    expect(item(5).why, '3 reports: spam ×2, abuse');
    expect(
      with_({
        'report_count': 1,
        'reasons': {'spam': 1},
      }).why,
      '1 report: spam',
    );
    expect(
      with_({
        'needs_review': true,
        'ai': {'category': 'harassment', 'score': 0.74},
      }).why,
      'AI: harassment, 74%',
    );
    expect(with_({'needs_review': true}).why, 'Flagged by the word list');
    expect(with_({'status': 'hidden'}).why, 'Hidden');
  });

  test('a log row reads as a sentence', () {
    ModLogEntry e(
      String action, {
      String? account,
      String? author,
      String? note,
      String? target,
    }) => ModLogEntry(
      id: 1,
      at: DateTime(2026),
      action: action,
      actor: 'svoer',
      account: account,
      commentAuthor: author,
      note: note,
      target: target,
    );
    expect(
      e('delete', author: 'SunGodNika').sentence,
      'svoer deleted a comment by SunGodNika',
    );
    expect(
      e('dismiss', author: 'FAIZANN').sentence,
      'svoer dismissed a report on a comment by FAIZANN',
    );
    expect(e('hide').sentence, 'svoer hid a comment');
    expect(
      e('set_role', account: 'Bakugo', note: 'mod').sentence,
      'svoer made Bakugo a mod',
    );
    expect(
      e('set_role', account: 'Bakugo', note: 'user').sentence,
      'svoer removed Bakugo as a mod',
    );
    expect(
      e('ban', account: 'xzy', note: '7 days').sentence,
      'svoer banned xzy',
    );
    expect(e('pause', target: '*').sentence, 'svoer paused all comments');
    expect(
      e('resume', target: 'mb:5').sentence,
      'svoer resumed comments on mb:5',
    );
  });

  test('acting removes the item; a refusal keeps it and is rethrown', () async {
    final api = FakeMod();
    final c = ModerationCubit(api, 'reports');
    await c.load();
    expect(c.state.items.length, 2);
    await c.act(c.state.items.first, (a) => a.restore(1));
    expect(api.calls, ['restore1']);
    expect(c.state.items.map((e) => e.comment.id), [2]);
    api.fail = true;
    await expectLater(
      c.act(c.state.items.first, (a) => a.delete(2)),
      throwsA(isA<CommentsException>()),
    );
    expect(c.state.items.length, 1);
  });

  test(
    'older queue entries remain reachable after actions and failed loads',
    () async {
      final api = FakeMod();
      final cubit = ModerationCubit(api, 'reports');
      addTearDown(cubit.close);
      await cubit.load();
      for (final item in cubit.state.items) {
        await cubit.act(item, (api) => api.dismiss(item.comment.id));
      }
      expect(cubit.state.items, isEmpty);
      expect(cubit.state.next, 2);

      api.fail = true;
      await expectLater(cubit.loadMore(), throwsA(isA<CommentsException>()));
      expect(cubit.state.next, 2);
      expect(cubit.state.loadingMore, isFalse);

      api.fail = false;
      await cubit.loadMore();
      await cubit.loadMore();
      expect(cubit.state.items.single.comment.id, 3);
      expect(cubit.state.next, isNull);
      expect(api.queueCursors, [null, 2, 2]);
    },
  );

  testWidgets('moderation screen appends older entries with Load more', (
    tester,
  ) async {
    final api = FakeMod();
    final account = CommentsAccountCubit(FakeApi());
    sl.registerSingleton<ModerationApi>(api);
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<ModerationApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });
    await tester.pumpWidget(const MaterialApp(home: ModerationScreen()));
    await tester.pumpAndSettle();

    final loadMore = find.text('Load more');
    await tester.scrollUntilVisible(
      loadMore,
      160,
      scrollable: find.descendant(
        of: find.byType(RefreshIndicator),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(loadMore);
    await tester.pumpAndSettle();
    expect(api.queueCursors, [null, 2]);
    expect(loadMore, findsNothing);
  });

  test('banned list loads and unban removes the row', () async {
    final api = FakeMod();
    final c = ModerationCubit(api, 'banned');
    await c.load();
    expect(c.state.banned.length, 2);
    await c.unban(c.state.banned.first);
    expect(c.state.banned.single.ref, 'b');
    expect(api.calls, ['unbana']);
  });
}
