import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/moderation.dart';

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
  void _c(String s) {
    if (fail) throw const CommentsException('NOT_ALLOWED');
    calls.add(s);
  }

  @override
  Future<List<ModItem>> queue(String kind) async => [item(1), item(2)];
  @override
  Future<List<BannedAccount>> banned() async => [
    const BannedAccount(ref: 'a', permanent: true),
    const BannedAccount(ref: 'b', permanent: false),
  ];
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
