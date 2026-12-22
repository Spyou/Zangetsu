import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/series_groups.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('series_group_store');
    Hive.init(dir.path);
    await Hive.openBox(SeriesGroupStore.boxName);
    await Hive.openBox(SeriesGroupStore.syncMetaBox);
  });

  tearDown(() async {
    await Hive.deleteFromDisk();
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  test('create + add + reorder + remove round-trips in order', () async {
    final store = SeriesGroupStore();
    final g = (await store.create('Fate'))!;
    await store.addMember(g.id, 'a::1');
    await store.addMember(g.id, 'a::2');
    await store.addMember(g.id, 'a::1'); // dup into same group: no-op
    await store.moveMember(g.id, 'a::2', 0);
    expect(store.groupOf('a::1')!.memberKeys, ['a::2', 'a::1']);
    await store.removeMember(g.id, 'a::2');
    expect(store.groupOf('a::1')!.memberKeys, ['a::1']);
  });

  test('adding a key already in another group moves it exclusively', () async {
    final store = SeriesGroupStore();
    final a = (await store.create('A'))!;
    final b = (await store.create('B'))!;
    await store.addMember(a.id, 'x::1');
    await store.addMember(b.id, 'x::1');
    expect(store.groupOf('x::1')!.id, b.id);
    final refreshedA = store.all().firstWhere((g) => g.id == a.id);
    expect(refreshedA.memberKeys, isEmpty);
  });

  test(
    'purgeTitle drops from its group and auto-deletes an emptied group',
    () async {
      final store = SeriesGroupStore();
      final g = (await store.create('A'))!;
      await store.addMember(g.id, 's::9');
      await store.purgeTitle('s::9');
      expect(store.all().any((x) => x.id == g.id), isFalse);
    },
  );

  test('purgeTitle leaves a multi-member group intact', () async {
    final store = SeriesGroupStore();
    final g = (await store.create('A'))!;
    await store.addMember(g.id, 's::1');
    await store.addMember(g.id, 's::2');
    await store.purgeTitle('s::1');
    final remaining = store.all().firstWhere((x) => x.id == g.id);
    expect(remaining.memberKeys, ['s::2']);
  });

  test(
    'a single-member group stays a group until explicitly deleted',
    () async {
      final store = SeriesGroupStore();
      final g = (await store.create('A'))!;
      await store.addMember(g.id, 's::1');
      expect(store.all().single.memberKeys, ['s::1']);
    },
  );

  test(
    'delete removes the group but leaves no title data behind to check',
    () async {
      final store = SeriesGroupStore();
      final g = (await store.create('A'))!;
      await store.addMember(g.id, 's::1');
      await store.delete(g.id);
      expect(store.all(), isEmpty);
    },
  );

  test('pull replaces groups, cloud wins', () async {
    final remote = _FakeSeriesGroupRemote();
    final store = SeriesGroupStore(
      remote: remote,
      currentUserId: () => 'user-1',
    );
    final g = (await store.create('A'))!;
    await store.addMember(g.id, 'a');
    remote.rows = [
      {
        'id': g.id,
        'title': 'A',
        'position': 0,
        'member_keys': ['b', 'a'],
        'cover_mode': 'auto',
        'cover_member_key': null,
      },
    ];
    final before = store.revision.value;
    await store.pullFromCloud();
    expect(store.groupOf('b')!.memberKeys, ['b', 'a']);
    expect(store.revision.value, before + 1);
  });

  test('pullFromCloudIfStale skips inside maxAge, runs once stale', () async {
    final remote = _FakeSeriesGroupRemote();
    final store = SeriesGroupStore(
      remote: remote,
      currentUserId: () => 'user-1',
    );
    remote.rows = [
      {
        'id': 'g1',
        'title': 'A',
        'position': 0,
        'member_keys': <String>[],
        'cover_mode': 'auto',
        'cover_member_key': null,
      },
    ];
    await store.pullFromCloudIfStale();
    expect(remote.listCalls, 1);
    await store.pullFromCloudIfStale();
    expect(remote.listCalls, 1);
    await store.pullFromCloudIfStale(maxAge: Duration.zero);
    expect(remote.listCalls, 2);
  });

  group('cloud sync', () {
    late _FakeSeriesGroupRemote remote;
    String? uid;
    SeriesGroupStore newStore() =>
        SeriesGroupStore(remote: remote, currentUserId: () => uid);

    setUp(() {
      remote = _FakeSeriesGroupRemote();
      uid = null;
    });

    test('an empty account gets the phone\'s groups, none are lost', () async {
      final old = SeriesGroupStore();
      final g = (await old.create('Fate'))!;
      await old.addMember(g.id, 'a::1');

      uid = 'user-1';
      final store = newStore();
      await store.pullFromCloud();

      expect(store.all().single.memberKeys, ['a::1']);
      expect(remote.rows.single['title'], 'Fate');
    });

    test('a group made before signing in is sent after it', () async {
      final store = newStore();
      await store.create('Guest');
      uid = 'user-1';
      await store.pullFromCloud();
      expect(remote.rows.single['title'], 'Guest');
      expect(store.all().single.title, 'Guest');
    });

    test('two phones end up with both sets of groups', () async {
      uid = 'user-1';
      remote.rows = [_row('other', 'From phone B')];
      final store = newStore();
      await store.create('From phone A');
      await store.pullFromCloud();

      expect(store.all().map((g) => g.title), {'From phone A', 'From phone B'});
      expect(remote.rows, hasLength(2));
    });

    test('changes made offline survive a pull and are sent later', () async {
      uid = 'user-1';
      remote.rows = [_row('gone', 'Deleted here'), _row('kept', 'Old name')];
      final store = newStore();
      await store.pullFromCloud();

      remote.failWrites = true;
      await store.delete('gone');
      await store.rename('kept', 'New name');
      await store.create('Made offline');
      await store.pullFromCloud();
      expect(store.all().map((g) => g.title), {'New name', 'Made offline'});

      remote.failWrites = false;
      await store.pullFromCloudIfStale(); // fresh, but still retries
      expect(remote.rows.map((r) => r['title']), {'New name', 'Made offline'});
    });

    test('a failed read changes nothing', () async {
      uid = 'user-1';
      final store = newStore();
      await store.create('A');
      remote.failReads = true;
      await store.pullFromCloud();
      expect(store.all().single.title, 'A');
    });

    test('a change made during a pull is not overwritten', () async {
      uid = 'user-1';
      remote.rows = [_row('g', 'Old')];
      final store = newStore();
      await store.pullFromCloud();
      remote.duringRead = () async {
        await store.rename('g', 'New');
        await pumpEventQueue();
      };
      await store.pullFromCloud();
      expect(store.all().single.title, 'New');
    });

    test('another account never receives these groups', () async {
      uid = 'user-1';
      final store = newStore();
      remote.failWrites = true;
      await store.create('Private');
      await store.pullFromCloud();

      uid = 'user-2';
      remote.failWrites = false;
      await store.pullFromCloud();
      expect(remote.rows, isEmpty);
      expect(store.all(), isEmpty);
    });

    test('signing out clears groups only once the account has them', () async {
      uid = 'user-1';
      final store = newStore();
      remote.failWrites = true;
      await store.create('A');
      await store.pullFromCloud();
      await store.forgetUser();
      expect(store.all(), hasLength(1));

      remote.failWrites = false;
      await store.pullFromCloud();
      await store.forgetUser();
      expect(store.all(), isEmpty);

      await store.pullFromCloud();
      expect(store.all().single.title, 'A');
    });
  });
}

Map<String, dynamic> _row(String id, String title) => {
  'id': id,
  'title': title,
  'position': 0,
  'member_keys': <String>[],
  'cover_mode': 'auto',
  'cover_member_key': null,
};

class _FakeSeriesGroupRemote implements SeriesGroupRemote {
  List<Map<String, dynamic>> rows = [];
  int listCalls = 0;
  bool failWrites = false;
  bool failReads = false;
  Future<void> Function()? duringRead;

  @override
  Future<List<Map<String, dynamic>>> groupsFor(String uid) async {
    listCalls++;
    if (failReads) throw StateError('offline');
    final answer = [...rows];
    await duringRead?.call();
    return answer;
  }

  @override
  Future<void> upsertGroup(Map<String, dynamic> row) async {
    if (failWrites) throw StateError('offline');
    rows = [...rows.where((r) => r['id'] != row['id']), row];
  }

  @override
  Future<void> deleteGroup(String uid, String id) async {
    if (failWrites) throw StateError('offline');
    rows = rows.where((r) => r['id'] != id).toList();
  }
}
