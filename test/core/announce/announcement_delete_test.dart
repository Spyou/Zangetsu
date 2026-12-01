import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';

/// Deleting a notification must stick: the feed is fetched again on every launch
/// and a push can be recorded twice, and both only ever call `has` / `saveNew`.
Announcement _a(String id) => Announcement(id: id, title: 'T $id', body: 'B');

void main() {
  late Directory dir;
  late AnnouncementStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('announce-delete');
    Hive.init(dir.path);
    await AnnouncementStore.init();
    store = AnnouncementStore();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'remove deletes the item and it stays gone when the feed returns it',
    () async {
      await store.saveNew(_a('x'), 1);
      expect(store.all().map((a) => a.id), ['x']);

      await store.remove('x');
      expect(store.all(), isEmpty);
      expect(store.isDeleted('x'), isTrue);
      // What the feed and push code ask before adding anything.
      expect(store.has('x'), isTrue);
      await store.saveNew(_a('x'), 2); // the next launch fetches it again
      expect(store.all(), isEmpty, reason: 'must not come back');
    },
  );

  test(
    'a deleted item does not count as unseen and is not in the list',
    () async {
      await store.saveNew(_a('a'), 1);
      await store.saveNew(_a('b'), 2);
      expect(store.unseenCount(), 2);
      await store.remove('a');
      expect(
        store.unseenCount(),
        1,
        reason: 'the deletion record is not an item',
      );
      await store.markAllSeen();
      expect(store.unseenCount(), 0);
      expect(store.all().map((a) => a.id), ['b']);
    },
  );

  test('undo brings the item back exactly, and forgets the deletion', () async {
    await store.saveNew(_a('x'), 7);
    await store.markSeen('x');
    final raw = await store.remove('x');
    expect(raw, isNotNull);

    await store.putBack(raw!);
    expect(store.isDeleted('x'), isFalse);
    expect(store.all().single.id, 'x');
    expect(store.isUnseen('x'), isFalse, reason: 'seen state is kept');
  });

  test(
    'clear all removes everything, keeps it removed, and undoes together',
    () async {
      for (var i = 0; i < 5; i++) {
        await store.saveNew(_a('n$i'), i);
      }
      final removed = await store.clearAll();
      expect(removed, hasLength(5));
      expect(store.all(), isEmpty);
      for (var i = 0; i < 5; i++) {
        await store.saveNew(_a('n$i'), 99);
      }
      expect(store.all(), isEmpty, reason: 'a feed refresh brings none back');

      for (final r in removed) {
        await store.putBack(r);
      }
      expect(store.all(), hasLength(5));
    },
  );

  test('deleting one item leaves the rest alone', () async {
    await store.saveNew(_a('keep'), 1);
    await store.saveNew(_a('drop'), 2);
    await store.remove('drop');
    expect(store.all().map((a) => a.id), ['keep']);
    expect(store.isDeleted('keep'), isFalse);
  });

  test('a very long id still works (the box key limit is 255 bytes)', () async {
    final id = 'push_${'x' * 400}';
    await store.saveNew(_a(id), 1);
    await store.remove(id);
    expect(store.isDeleted(id), isTrue);
    await store.saveNew(_a(id), 2);
    expect(store.all(), isEmpty);
  });

  test('removing something that is not there is harmless', () async {
    expect(await store.remove('ghost'), isNull);
    expect(store.isDeleted('ghost'), isTrue, reason: 'and it stays blocked');
  });
}
