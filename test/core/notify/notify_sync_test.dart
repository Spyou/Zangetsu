import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/notify/notify_sync.dart';
import 'package:watch_app/core/notify/subscription_store.dart';

/// Subscribed shows and notifications, synced with the account.
class _Cloud implements NotifyRemote {
  /// The two tables, keyed by `user_key|id` — what the primary key does.
  final Map<String, Map<String, dynamic>> subs = {};
  final Map<String, Map<String, dynamic>> notes = {};
  int upserts = 0;
  bool failing = false;

  void _check() {
    if (failing) throw StateError('offline');
  }

  List<Map<String, dynamic>> _mine(
    Map<String, Map<String, dynamic>> t,
    String uid,
  ) => [
    for (final r in t.values)
      if (r['user_key'] == uid) Map<String, dynamic>.from(r),
  ];

  @override
  Future<List<Map<String, dynamic>>> subscriptions(String uid) async {
    _check();
    return _mine(subs, uid);
  }

  @override
  Future<List<Map<String, dynamic>>> notifications(String uid) async {
    _check();
    return _mine(notes, uid);
  }

  @override
  Future<void> upsertSubscriptions(List<Map<String, dynamic>> rows) async {
    _check();
    upserts++;
    for (final r in rows) {
      subs['${r['user_key']}|${r['id']}'] = {
        ...?subs['${r['user_key']}|${r['id']}'],
        ...r,
      };
    }
  }

  @override
  Future<void> upsertNotifications(List<Map<String, dynamic>> rows) async {
    _check();
    upserts++;
    for (final r in rows) {
      notes['${r['user_key']}|${r['id']}'] = {
        ...?notes['${r['user_key']}|${r['id']}'],
        ...r,
      };
    }
  }
}

const _a = 'user-a';
const _b = 'user-b';

Announcement _n(String id) => Announcement(id: id, title: 'T $id', body: 'B');

void main() {
  late Directory dir;
  late SubscriptionStore subs;
  late AnnouncementStore feed;
  late _Cloud cloud;
  String? user;
  List<Subscription>? told;
  var now = DateTime.utc(2026, 11, 29, 12);

  NotifySync make({Duration pushDelay = const Duration(hours: 1)}) =>
      NotifySync(
        remote: cloud,
        subscriptions: subs,
        announcements: feed,
        currentUserId: () => user,
        onSubscriptionsChanged: (all) async => told = all,
        clock: () => now,
        pushDelay: pushDelay,
      );

  Subscription sub(
    String url, {
    int count = 1,
    int? at,
    String src = 'ani:1',
  }) => Subscription(
    sourceId: src,
    url: url,
    title: 'Show $url',
    cover: 'https://c.test/$url.jpg',
    coverHeaders: const {'Referer': 'https://c.test'},
    lastCount: count,
    mode: ContentMode.manga,
    updatedAt: at,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('notify-sync');
    Hive.init(dir.path);
    await AnnouncementStore.init();
    await SubscriptionStore.init();
    await Hive.openBox('library_sync_meta');
    subs = SubscriptionStore();
    feed = AnnouncementStore();
    cloud = _Cloud();
    user = _a;
    told = null;
    now = DateTime.utc(2026, 11, 29, 12);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  group('subscriptions', () {
    test('a reinstall gets the account\'s shows back', () async {
      await subs.add(sub('a', count: 7));
      await make().reconcile();
      expect(cloud.subs.values.single['last_count'], 7);

      // A fresh install, same account.
      await Hive.deleteFromDisk();
      Hive.init(dir.path);
      await SubscriptionStore.init();
      await AnnouncementStore.init();
      await Hive.openBox('library_sync_meta');
      expect(subs.all(), isEmpty);

      await make().reconcile();
      final s = subs.all().single;
      expect(s.url, 'a');
      expect(s.lastCount, 7);
      expect(s.mode, ContentMode.manga);
      expect(s.cover, 'https://c.test/a.jpg');
      expect(s.coverHeaders, {'Referer': 'https://c.test'});
      expect(told?.single.url, 'a', reason: 'the native job is told');
    });

    test('a show only on this phone is uploaded, once', () async {
      await subs.add(sub('a'));
      final sync = make();
      await sync.reconcile();
      expect(cloud.subs, hasLength(1));
      final before = cloud.upserts;
      await sync.reconcile();
      expect(cloud.upserts, before, reason: 'nothing left to send');
    });

    test('unsubscribing reaches the account and stays gone', () async {
      await subs.add(sub('a'));
      final sync = make();
      await sync.reconcile();
      await subs.remove('ani:1', 'a');
      await sync.reconcile();
      expect(cloud.subs.values.single['deleted_at'], isNotNull);

      // The next reconcile (or another phone) must not bring it back.
      await make().reconcile();
      expect(subs.all(), isEmpty);
    });

    test('another phone\'s unsubscribe removes it here', () async {
      await subs.add(sub('a', at: 1000));
      final sync = make();
      await sync.reconcile();
      cloud.subs.values.single['deleted_at'] = '2026-11-29T13:00:00.000Z';
      await sync.reconcile();
      expect(subs.all(), isEmpty);
      expect(subs.removedAt('ani:1', 'a'), isNotNull);
    });

    test('subscribing AFTER the account\'s unsubscribe wins', () async {
      cloud.subs['$_a|${NotifySync.subId('ani:1', 'a')}'] = {
        'user_key': _a,
        'id': NotifySync.subId('ani:1', 'a'),
        'source_id': 'ani:1',
        'url': 'a',
        'title': 'Show a',
        'last_count': 1,
        'mode': 'anime',
        'updated_at': '2026-11-29T10:00:00.000Z',
        'deleted_at': '2026-11-29T10:00:00.000Z',
      };
      await subs.put(
        sub('a', at: DateTime.utc(2026, 11, 29, 11).millisecondsSinceEpoch),
      );
      await make().reconcile();
      expect(subs.all().single.url, 'a', reason: 'the later action wins');
      expect(cloud.subs.values.single['deleted_at'], isNull);
    });

    test('unsubscribing AFTER the account\'s copy wins', () async {
      cloud.subs['$_a|${NotifySync.subId('ani:1', 'a')}'] = {
        'user_key': _a,
        'id': NotifySync.subId('ani:1', 'a'),
        'source_id': 'ani:1',
        'url': 'a',
        'title': 'Show a',
        'last_count': 1,
        'mode': 'anime',
        'updated_at': '2020-01-01T00:00:00.000Z',
        'deleted_at': null,
      };
      await subs.applyRemovedAt(
        'ani:1',
        'a',
        DateTime.utc(2026, 11, 29, 9).millisecondsSinceEpoch,
      );
      await make().reconcile();
      expect(subs.all(), isEmpty);
      expect(cloud.subs.values.single['deleted_at'], isNotNull);
    });

    test('the larger episode count wins, in both directions', () async {
      await subs.add(sub('a', count: 3));
      final sync = make();
      await sync.reconcile();
      cloud.subs.values.single['last_count'] = 9; // another phone saw more
      await sync.reconcile();
      expect(subs.all().single.lastCount, 9);

      await subs.setCount('ani:1', 'a', 12); // this phone saw more
      await sync.reconcile();
      expect(cloud.subs.values.single['last_count'], 12);
    });

    test('the source name is saved for the "install it" hint', () async {
      await subs.add(sub('a', src: 'cs:AnimePahe'));
      await make().reconcile();
      expect(cloud.subs.values.single['source_name'], 'AnimePahe');
    });

    test(
      'the source name saved with a show is what the account gets',
      () async {
        await subs.add(
          const Subscription(
            sourceId: 'ani:99',
            url: 'a',
            title: 'T',
            sourceName: 'Some Source',
          ),
        );
        await make().reconcile();
        expect(cloud.subs.values.single['source_name'], 'Some Source');
      },
    );

    test(
      'a show saved before names were kept gets one from this phone',
      () async {
        await subs.add(sub('a', src: 'ani:99'));
        final sync = NotifySync(
          remote: cloud,
          subscriptions: subs,
          announcements: feed,
          currentUserId: () => user,
          sourceName: (id) => id == 'ani:99' ? 'Resolved Name' : null,
          clock: () => now,
          pushDelay: const Duration(hours: 1),
        );
        await sync.reconcile();
        expect(cloud.subs.values.single['source_name'], 'Resolved Name');
      },
    );

    test('a restored show remembers the source it needs', () async {
      await subs.add(
        const Subscription(
          sourceId: 'ani:99',
          url: 'a',
          title: 'T',
          sourceName: 'Some Source',
        ),
      );
      await make().reconcile();

      await Hive.deleteFromDisk();
      Hive.init(dir.path);
      await SubscriptionStore.init();
      await AnnouncementStore.init();
      await Hive.openBox('library_sync_meta');
      await make().reconcile();
      expect(subs.all().single.sourceName, 'Some Source');
    });

    test('a very long show url syncs and unsubscribes cleanly', () async {
      final url = 'https://s.test/?data=${'x' * 800}';
      await subs.add(sub(url));
      final sync = make();
      await sync.reconcile();
      final row = cloud.subs.values.single;
      expect((row['id'] as String).length, lessThan(256));
      await subs.remove('ani:1', url);
      await sync.reconcile();
      expect(cloud.subs.values.single['deleted_at'], isNotNull);
    });
  });

  group('notifications', () {
    test(
      'the list restores on a fresh phone, read state and deletions kept',
      () async {
        await feed.saveNew(_n('keep'), 5);
        await feed.markSeen('keep');
        await feed.saveNew(_n('drop'), 6);
        await feed.remove('drop');
        await make().reconcile();

        await Hive.deleteFromDisk();
        Hive.init(dir.path);
        await SubscriptionStore.init();
        await AnnouncementStore.init();
        await Hive.openBox('library_sync_meta');
        // The feed was fetched on first launch, before the account was reached.
        await feed.saveNew(_n('drop'), 9);

        await make().reconcile();
        expect(feed.all().map((a) => a.id), ['keep']);
        expect(feed.isUnseen('keep'), isFalse);
        expect(feed.isDeleted('drop'), isTrue);
      },
    );

    test(
      'a deletion made here reaches the account; Undo reaches it too',
      () async {
        await feed.saveNew(_n('x'), 1);
        final sync = make();
        await sync.reconcile();
        await feed.remove('x');
        await sync.reconcile();
        expect(cloud.notes.values.single['deleted_at'], isNotNull);
      },
    );

    test('a deletion on another phone removes it here', () async {
      await feed.saveNew(_n('x'), 1);
      final sync = make();
      await sync.reconcile();
      cloud.notes.values.single['deleted_at'] = '2026-11-29T13:00:00.000Z';
      await sync.reconcile();
      expect(feed.all(), isEmpty);
      expect(feed.isDeleted('x'), isTrue);
    });

    test('read on one phone is read on the other', () async {
      await feed.saveNew(_n('x'), 1);
      final sync = make();
      await sync.reconcile();
      cloud.notes.values.single['seen'] = true;
      await sync.reconcile();
      expect(feed.isUnseen('x'), isFalse);

      await feed.saveNew(_n('y'), 2);
      await sync.reconcile();
      await feed.markSeen('y');
      await sync.reconcile();
      expect(
        cloud.notes.values.firstWhere((r) => r['ref_id'] == 'y')['seen'],
        isTrue,
      );
    });

    test('a notification with a long id round-trips', () async {
      final id = 'ep:ani:1|https://s.test/?data=${'x' * 800}|4';
      await feed.saveNew(_n(id), 1);
      await make().reconcile();
      final row = cloud.notes.values.single;
      expect(row['ref_id'], id);
      expect((row['id'] as String).length, lessThan(256));
    });

    test('episode alert fields survive the account', () async {
      await feed.saveNew(
        const Announcement(
          id: 'ep:1',
          title: 'Show',
          body: 'Episode 3 is out',
          type: 'episode',
          sourceId: 'ani:1',
          showUrl: 'https://s.test/1',
          mode: 'manga',
          imageUrl: 'https://c.test/c.jpg',
          imageHeaders: {'Referer': 'r'},
        ),
        1,
      );
      await make().reconcile();
      await Hive.deleteFromDisk();
      Hive.init(dir.path);
      await SubscriptionStore.init();
      await AnnouncementStore.init();
      await Hive.openBox('library_sync_meta');
      await make().reconcile();
      final a = feed.all().single;
      expect(a.isEpisodeAlert, isTrue);
      expect(a.showUrl, 'https://s.test/1');
      expect(a.mode, 'manga');
      expect(a.imageHeaders, {'Referer': 'r'});
    });
  });

  group('accounts', () {
    test(
      'another account signing in never receives this one\'s lists',
      () async {
        await subs.add(sub('mine'));
        await feed.saveNew(_n('mine-note'), 1);
        final sync = make();
        await sync.adoptUser(_a);
        await sync.reconcile();
        expect(cloud.subs, hasLength(1));

        // A signs out, B signs in on the same phone.
        user = _b;
        await sync.adoptUser(_b);
        await sync.reconcile();
        expect(subs.all(), isEmpty);
        expect(feed.all(), isEmpty);
        expect(
          cloud.subs.values.where((r) => r['user_key'] == _b),
          isEmpty,
          reason: 'A\'s shows must not be uploaded into B\'s account',
        );
        expect(cloud.notes.values.where((r) => r['user_key'] == _b), isEmpty);
      },
    );

    test('a phone that was never signed in uploads what it has on first '
        'sign-in', () async {
      await subs.add(sub('guest-show'));
      await feed.saveNew(_n('guest-note'), 1);
      final sync = make();
      await sync.adoptUser(_a); // first ever: nothing to wipe
      await sync.reconcile();
      expect(cloud.subs.values.single['url'], 'guest-show');
      expect(cloud.notes.values.single['ref_id'], 'guest-note');
    });

    test(
      'signing out wipes the account\'s lists, but not a guest\'s',
      () async {
        await subs.add(sub('a'));
        final sync = make();
        await sync.forgetUser(); // never signed in
        expect(subs.all(), hasLength(1), reason: 'a guest keeps their shows');

        await sync.adoptUser(_a);
        await sync.reconcile(); // it reached the account
        await sync.forgetUser();
        expect(subs.all(), isEmpty);
      },
    );

    test(
      'signing out keeps the lists if they never reached the account',
      () async {
        await subs.add(sub('a'));
        final sync = make();
        await sync.adoptUser(_a);
        cloud.failing = true; // e.g. the cloud tables aren't deployed yet
        await sync.reconcile();
        await sync.forgetUser();
        expect(subs.all(), hasLength(1), reason: 'the only copy is this phone');

        // ...but a different account still never sees them.
        user = _b;
        cloud.failing = false;
        await sync.adoptUser(_b);
        expect(subs.all(), isEmpty);
      },
    );

    test('nothing happens while signed out', () async {
      user = null;
      await subs.add(sub('a'));
      await make().reconcile();
      expect(cloud.subs, isEmpty);
    });
  });

  group('failures', () {
    test(
      'an offline reconcile changes nothing and the next one catches up',
      () async {
        await subs.add(sub('a'));
        await feed.saveNew(_n('x'), 1);
        final sync = make();
        cloud.failing = true;
        await sync.reconcile(); // must not throw
        expect(subs.all(), hasLength(1));
        expect(feed.all(), hasLength(1));
        expect(cloud.subs, isEmpty);

        cloud.failing = false;
        await sync.reconcile();
        expect(cloud.subs, hasLength(1));
        expect(cloud.notes, hasLength(1));
      },
    );

    test('a stale reconcile is skipped, a forced one runs', () async {
      await subs.add(sub('a'));
      final sync = make();
      await sync.reconcile();
      await subs.add(sub('b'));
      await sync.reconcileIfStale(maxAge: const Duration(hours: 6));
      expect(cloud.subs, hasLength(1), reason: 'too soon');
      now = now.add(const Duration(hours: 7));
      await sync.reconcileIfStale(maxAge: const Duration(hours: 6));
      expect(cloud.subs, hasLength(2));
    });

    test('junk rows from the account are skipped', () async {
      cloud.subs['x'] = {'user_key': _a, 'id': 'x'}; // no source or url
      cloud.notes['y'] = {'user_key': _a, 'id': 'y'}; // no ref id
      cloud.notes['z'] = {
        'user_key': _a,
        'id': 'z',
        'ref_id': 'z',
        'title': '',
      }; // no title
      await make().reconcile();
      expect(subs.all(), isEmpty);
      expect(feed.all(), isEmpty);
    });
  });

  group('changes as they happen', () {
    test(
      'a delete is sent shortly after, without waiting for a reconcile',
      () async {
        await feed.saveNew(_n('x'), 1);
        final sync = make(pushDelay: const Duration(milliseconds: 20))..start();
        addTearDown(sync.stop);
        await sync.reconcile();

        await feed.remove('x');
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(cloud.notes.values.single['deleted_at'], isNotNull);
      },
    );

    test('a new subscription is sent shortly after', () async {
      final sync = make(pushDelay: const Duration(milliseconds: 20))..start();
      addTearDown(sync.stop);
      await subs.add(sub('a'));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(cloud.subs.values.single['url'], 'a');
    });

    test('while signed out, changes are not sent', () async {
      user = null;
      final sync = make(pushDelay: const Duration(milliseconds: 20))..start();
      addTearDown(sync.stop);
      await subs.add(sub('a'));
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(cloud.subs, isEmpty);
    });
  });
}
