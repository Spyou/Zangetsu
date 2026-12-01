import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/backup/backup_payload.dart';
import 'package:watch_app/core/backup/backup_service.dart';
import 'package:watch_app/core/backup/library_backup.dart';
import 'package:watch_app/core/backup/notifications_backup.dart';
import 'package:watch_app/core/backup/settings_backup.dart';
import 'package:watch_app/core/backup/sources_backup.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/notify/subscription_store.dart';

/// The Notifications & subscribed shows bundle.
Announcement _a(String id) => Announcement(id: id, title: 'T $id', body: 'B');

Subscription _s(String url, {int count = 1, String source = 'ani:1'}) =>
    Subscription(
      sourceId: source,
      url: url,
      title: 'Show $url',
      cover: 'https://c.test/$url.jpg',
      coverHeaders: const {'Referer': 'https://c.test'},
      lastCount: count,
      mode: ContentMode.manga,
    );

void main() {
  late Directory dir;
  late AnnouncementStore feed;
  late SubscriptionStore subs;
  List<Subscription>? synced;
  late NotificationsBackup backup;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('notif-backup');
    Hive.init(dir.path);
    await AnnouncementStore.init();
    await SubscriptionStore.init();
    feed = AnnouncementStore();
    subs = SubscriptionStore();
    synced = null;
    backup = NotificationsBackup(
      subscriptions: () => subs,
      announcements: () => feed,
      onSubscriptionsChanged: (all) async => synced = all,
    );
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'build holds the subscriptions, the notifications and the deleted ids',
    () async {
      await subs.add(_s('a'));
      await feed.saveNew(_a('keep'), 5);
      await feed.markSeen('keep');
      await feed.saveNew(_a('drop'), 6);
      await feed.remove('drop');

      final data = backup.build();
      expect((data['subscriptions'] as List).single['url'], 'a');
      final rows = data['notifications'] as List;
      expect(rows.single['id'], 'keep');
      expect(rows.single['seen'], isTrue);
      expect(rows.single['receivedAt'], 5);
      expect(data['deleted'], ['drop']);
    },
  );

  test('a backup restores onto an empty phone exactly', () async {
    await subs.add(_s('a', count: 7));
    await feed.saveNew(_a('keep'), 5);
    await feed.markSeen('keep');
    await feed.saveNew(_a('drop'), 6);
    await feed.remove('drop');
    final data = backup.build();

    // A fresh install.
    await Hive.deleteFromDisk();
    Hive.init(dir.path);
    await AnnouncementStore.init();
    await SubscriptionStore.init();
    expect(subs.all(), isEmpty);

    final failures = await backup.merge(data);
    expect(failures, isEmpty);
    final s = subs.all().single;
    expect(s.url, 'a');
    expect(s.lastCount, 7);
    expect(s.mode, ContentMode.manga);
    expect(s.coverHeaders, {'Referer': 'https://c.test'});
    expect(feed.all().map((n) => n.id), ['keep']);
    expect(feed.isUnseen('keep'), isFalse, reason: 'seen state kept');
    expect(feed.isDeleted('drop'), isTrue);
    expect(synced?.single.url, 'a', reason: 'the native job is told');
  });

  test('restore never adds a notification that was deleted', () async {
    await feed.saveNew(_a('x'), 1);
    final data = backup.build(); // x listed...
    (data['deleted'] as List).add('x'); // ...and deleted in the same backup
    final failures = await backup.merge(data);
    expect(failures, isEmpty);
    expect(feed.all(), isEmpty);
    expect(feed.isDeleted('x'), isTrue);
  });

  test(
    'a deletion in the backup removes what the feed already put back',
    () async {
      // A reinstall: the feed was fetched on first launch, before the restore.
      await feed.saveNew(_a('news'), 9);
      await backup.merge({
        'deleted': ['news'],
      });
      expect(feed.all(), isEmpty);
      expect(feed.isDeleted('news'), isTrue);
    },
  );

  test('restoring twice changes nothing', () async {
    await subs.add(_s('a'));
    await feed.saveNew(_a('n'), 1);
    final data = backup.build();
    await backup.merge(data);
    await backup.merge(data);
    expect(subs.all(), hasLength(1));
    expect(feed.all(), hasLength(1));
  });

  test('a show on both sides keeps the larger episode count', () async {
    await subs.add(_s('a', count: 3));
    await backup.merge({
      'subscriptions': [_s('a', count: 9).toMap()],
    });
    expect(subs.all().single.lastCount, 9);
    await backup.merge({
      'subscriptions': [_s('a', count: 2).toMap()],
    });
    expect(subs.all().single.lastCount, 9, reason: 'never goes back');
  });

  test('notifications already here keep their own seen state', () async {
    await feed.saveNew(_a('n'), 1);
    await feed.markSeen('n');
    await backup.merge({
      'notifications': [
        {'id': 'n', 'title': 'T n', 'seen': false, 'receivedAt': 1},
      ],
    });
    expect(feed.isUnseen('n'), isFalse);
  });

  test('junk is skipped and the good entries still restore', () async {
    final failures = await backup.merge({
      'subscriptions': [
        5,
        'x',
        {'sourceId': '', 'url': 'u'},
        {'sourceId': 'ani:1', 'url': ''},
        _s('good').toMap(),
      ],
      'notifications': [
        7,
        {'id': '', 'title': 'no id'},
        {'id': 'no-title'},
        {
          'id': 'ok',
          'title': 'Fine',
          'actionUrl': 'javascript:alert(1)',
          'mode': 'not-a-mode',
          'imageHeaders': 'nope',
          'seen': 'yes',
          'receivedAt': 'never',
        },
      ],
      'deleted': [1, null, '', 'gone'],
    });
    expect(failures, isEmpty);
    expect(subs.all().single.url, 'good');
    final ok = feed.all().single;
    expect(ok.id, 'ok');
    expect(ok.actionUrl, isNull, reason: 'only web links ever open');
    expect(ok.mode, isNull);
    expect(ok.imageHeaders, isNull);
    expect(
      feed.isUnseen('ok'),
      isTrue,
      reason: 'a non-bool seen is not "seen"',
    );
    expect(feed.isDeleted('gone'), isTrue);
  });

  test('the wrong shapes at the top level are ignored', () async {
    final failures = await backup.merge({
      'subscriptions': 'x',
      'notifications': {'a': 1},
      'deleted': 5,
    });
    expect(failures, isEmpty);
    expect(subs.all(), isEmpty);
    expect(feed.all(), isEmpty);
  });

  test(
    'a very long show url and notification id survive a round trip',
    () async {
      final url = 'https://s.test/?data=${'x' * 700}';
      final id = 'ep:ani:1|$url|4';
      await subs.add(_s(url));
      await feed.saveNew(_a(id), 1);
      await feed.remove(id);
      final data = backup.build();

      await Hive.deleteFromDisk();
      Hive.init(dir.path);
      await AnnouncementStore.init();
      await SubscriptionStore.init();
      await backup.merge(data);
      expect(subs.all().single.url, url);
      expect(feed.isDeleted(id), isTrue, reason: 'the id is kept, not a hash');
      expect(subs.contains('ani:1', url), isTrue);
    },
  );

  group('through the backup service', () {
    test('the bundle is written, selectable and restored on its own', () async {
      await subs.add(_s('a'));
      await feed.saveNew(_a('n'), 1);
      final service = BackupService(
        _NoSources(),
        _NoLibrary(),
        _NoSettings(),
        notifications: backup,
      );
      final payload = service.build({BackupBundle.notifications});
      expect((payload['bundles'] as Map).keys, ['notifications']);

      await Hive.deleteFromDisk();
      Hive.init(dir.path);
      await AnnouncementStore.init();
      await SubscriptionStore.init();
      final report = await service.restore(payload, {
        BackupBundle.notifications,
      });
      expect(report.restored, {BackupBundle.notifications});
      expect(report.hasFailures, isFalse);
      expect(subs.all(), hasLength(1));
      expect(feed.all(), hasLength(1));
    });

    test('an older backup with no such bundle restores fine', () async {
      final service = BackupService(
        _NoSources(),
        _NoLibrary(),
        _NoSettings(),
        notifications: backup,
      );
      final report = await service.restore(
        wrapPayload(const {}, createdAtIso: '2026-01-01T00:00:00Z'),
        BackupBundle.values.toSet(),
      );
      expect(report.restored, isEmpty);
    });
  });
}

class _NoSources implements SourcesBackup {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _NoLibrary implements LibraryBackup {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _NoSettings implements SettingsBackup {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}
