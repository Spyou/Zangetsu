import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/reading/read_store.dart';

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stats_summary');
    Hive.init(dir.path);
    await ResumeStore.init();
    await ReadStore.init();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Duration m(int n) => Duration(minutes: n);

  test('episodes: counts finished ones, skips hand-marked and short', () async {
    final s = ResumeStore();
    await s.save('src', 'showA', 'e1', m(24), m(24)); // finished
    await s.save('src', 'showA', 'e2', m(23), m(24)); // 95% finished
    await s.save('src', 'showB', 'e1', m(5), m(24)); // not finished
    await s.save(
      'src',
      'showC',
      'e1',
      m(1),
      Duration(seconds: 1),
    ); // bogus length
    await s.setWatched('src', 'showD', 'e1', watched: true); // by hand
    final r = s.finishedSummary();
    expect(r.count, 2);
    expect(r.ms, 48 * 60000);
    expect(r.shows, {'src::showA'});
  });

  test('episodes: fires the callback once, when it first finishes', () async {
    var fired = 0;
    final s = ResumeStore(onEpisodeFinished: (_) => fired++);
    await s.save('src', 'a', 'e1', m(10), m(24));
    expect(fired, 0);
    await s.save('src', 'a', 'e1', m(24), m(24));
    expect(fired, 1);
    await s.save('src', 'a', 'e1', m(24), m(24)); // autosave again
    expect(fired, 1);
    await s.setWatched('src', 'b', 'e1', watched: true);
    await s.save('src', 'b', 'e1', m(24), m(24)); // hand-marked
    expect(fired, 1);
  });

  test('chapters: counts read ones, skips hand-marked and 1-page', () async {
    var fired = 0;
    final s = ReadStore(onChapterFinished: () => fired++);
    await s.save('src', 'm1', 'c1', pos: 19, total: 20); // read
    await s.save('src', 'm1', 'c2', pos: 3, total: 20); // not
    await s.save('src', 'n1', 'c1', pos: 960, total: 1000); // novel, read
    await s.save('src', 'p1', 'c1', pos: 0, total: 1); // 1 page
    await s.setRead('src', 'h1', 'c1', read: true); // by hand
    final r = s.finishedSummary();
    expect(r.count, 2);
    expect(r.shows, {'src::m1', 'src::n1'});
    expect(fired, 2);
  });

  test('profiles stay apart', () async {
    var who = 'default';
    final s = ResumeStore(currentProfileId: () => who);
    await s.save('src', 'a', 'e1', m(24), m(24));
    who = 'kid';
    expect(s.finishedSummary().count, 0);
    await s.save('src', 'b', 'e1', m(24), m(24));
    expect(s.finishedSummary().shows, {'src::b'});
    who = 'default';
    expect(s.finishedSummary().shows, {'src::a'});
  });

  test('20,000 marks are summed in one quick pass', () async {
    final box = Hive.box<Map>(ResumeStore.boxName);
    final rows = <String, Map>{
      for (var i = 0; i < 20000; i++)
        'src::show${i ~/ 20}::ep$i': {
          'positionMs': i.isEven ? 1440000 : 1000,
          'durationMs': 1440000,
        },
    };
    await box.putAll(rows);
    final w = Stopwatch()..start();
    final r = ResumeStore().finishedSummary();
    w.stop();
    expect(r.count, 10000);
    expect(r.shows.length, 1000);
    // ignore: avoid_print
    print('finishedSummary over 20k marks: ${w.elapsedMilliseconds} ms');
    expect(w.elapsedMilliseconds, lessThan(1500));
  });
}
