import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/notify/episode_alert_log.dart';
import 'package:watch_app/core/notify/subscription_checker.dart';
import 'package:watch_app/core/notify/subscription_store.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';

/// New-episode alerts are also kept in the Notifications list, until the user
/// deletes them.
class _Repo implements CatalogueRepository {
  _Repo(this.count);
  final int count;
  @override
  Future<List<Episode>> episodes(
    String url, {
    String category = 'sub',
    String? sourceId,
  }) async => [
    for (var i = 0; i < count; i++)
      Episode(id: '$i', number: i + 1, title: 'Ep $i', url: '$url/$i'),
  ];
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory dir;
  late AnnouncementStore store;
  late SubscriptionStore subs;
  late EpisodeAlertLog log;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('episode-alerts');
    Hive.init(dir.path);
    await AnnouncementStore.init();
    await SubscriptionStore.init();
    store = AnnouncementStore();
    subs = SubscriptionStore();
    log = EpisodeAlertLog(store);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> record({int number = 12, String url = 'https://s.test/1'}) =>
      log.record(
        sourceId: 'ani:1',
        url: url,
        title: 'A Show',
        number: number,
        mode: ContentMode.anime,
        cover: 'https://s.test/c.jpg',
        coverHeaders: const {'Referer': 'https://s.test'},
      );

  test(
    'an alert lands in the list with what it needs to open the show',
    () async {
      await record();
      final a = store.all().single;
      expect(a.title, 'A Show');
      expect(a.body, 'Episode 12 is out');
      expect(a.type, 'episode');
      expect(a.isEpisodeAlert, isTrue);
      expect(a.sourceId, 'ani:1');
      expect(a.showUrl, 'https://s.test/1');
      expect(a.imageUrl, 'https://s.test/c.jpg');
      expect(a.imageHeaders, {'Referer': 'https://s.test'});
      expect(store.isUnseen(a.id), isTrue, reason: 'it lights the bell dot');
    },
  );

  test(
    'the same episode twice is one alert; the next episode is another',
    () async {
      await record();
      await record();
      expect(store.all(), hasLength(1));
      await record(number: 13);
      expect(store.all(), hasLength(2));
    },
  );

  test(
    'an alert the user deleted does not come back on the next check',
    () async {
      await record();
      await store.remove(store.all().single.id);
      await record(); // the same episode detected again
      expect(store.all(), isEmpty);
    },
  );

  test('a chapter says chapter', () async {
    await log.record(
      sourceId: 'mihon:9',
      url: 'https://m.test/1',
      title: 'A Manga',
      number: 40,
      mode: ContentMode.manga,
    );
    expect(store.all().single.body, 'Chapter 40 is out');
    expect(store.all().single.mode, 'manga');
  });

  test('a very long show url still records and can be deleted', () async {
    final url = 'https://s.test/?data=${'x' * 600}';
    await record(url: url);
    final a = store.all().single;
    await store.remove(a.id);
    await record(url: url);
    expect(store.all(), isEmpty);
  });

  test('the model round-trips the alert fields and keeps plain news plain', () {
    const news = Announcement(id: 'n', title: 'News', body: 'b');
    expect(Announcement.fromMap(news.toMap()).isEpisodeAlert, isFalse);
    expect(news.toMap().containsKey('sourceId'), isFalse);
    final alert = Announcement.fromMap(
      const Announcement(
        id: 'e',
        title: 'T',
        body: 'b',
        type: 'episode',
        sourceId: 'ani:1',
        showUrl: 'u',
        mode: 'novel',
        imageHeaders: {'a': 'b'},
      ).toMap(),
    );
    expect(alert.isEpisodeAlert, isTrue);
    expect(alert.mode, 'novel');
    expect(alert.imageHeaders, {'a': 'b'});
  });

  test('the checker records the alert when a show gains an episode', () async {
    await subs.add(
      const Subscription(
        sourceId: 'ani:1',
        url: 'https://s.test/1',
        title: 'A Show',
        cover: 'https://s.test/c.jpg',
        lastCount: 5,
      ),
    );
    await SubscriptionChecker(_Repo(6), subs, log).checkAll();
    expect(store.all().single.body, 'Episode 6 is out');
    expect(store.all().single.imageUrl, 'https://s.test/c.jpg');
  });

  test('the first check after subscribing records nothing', () async {
    await subs.add(
      const Subscription(
        sourceId: 'ani:1',
        url: 'https://s.test/1',
        title: 'A Show',
      ),
    );
    await SubscriptionChecker(_Repo(9), subs, log).checkAll();
    expect(store.all(), isEmpty, reason: 'a fresh subscribe is a baseline');
  });

  group('alerts from the native CloudStream worker', () {
    test('are recorded with the subscription\'s cover and mode', () async {
      await subs.add(
        const Subscription(
          sourceId: 'cs:Pahe',
          url: 'https://p.test/1',
          title: 'CS Show',
          cover: 'https://p.test/c.jpg',
        ),
      );
      await log.recordFromJson(
        '[{"apiName":"Pahe","url":"https://p.test/1","title":"x",'
        '"episode":7,"at":1700000000000}]',
        subs,
      );
      final a = store.all().single;
      expect(a.sourceId, 'cs:Pahe');
      expect(a.title, 'CS Show');
      expect(a.body, 'Episode 7 is out');
      expect(a.imageUrl, 'https://p.test/c.jpg');
    });

    test(
      'an unsubscribed show still records from the queue\'s own title',
      () async {
        await log.recordFromJson(
          '[{"apiName":"Gone","url":"https://g.test/1","title":"Old","episode":2}]',
          subs,
        );
        expect(store.all().single.title, 'Old');
      },
    );

    test(
      'junk in the queue is skipped, the good entry still records',
      () async {
        await log.recordFromJson(
          '[1,"x",{"apiName":"","url":"u","episode":3},'
          '{"apiName":"A","url":"https://a.test/1","episode":0},'
          '{"apiName":"A","url":"https://a.test/1","title":"Ok","episode":4}]',
          subs,
        );
        expect(store.all().map((a) => a.body), ['Episode 4 is out']);
        await log.recordFromJson('not json', subs);
        await log.recordFromJson('{"a":1}', subs);
        expect(store.all(), hasLength(1));
      },
    );

    test('collecting twice does not duplicate', () async {
      const raw =
          '[{"apiName":"A","url":"https://a.test/1","title":"T","episode":4}]';
      await log.recordFromJson(raw, subs);
      await log.recordFromJson(raw, subs);
      expect(store.all(), hasLength(1));
    });
  });
}
