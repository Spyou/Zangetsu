import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/reading/read_store.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';

void main() {
  late Directory dir;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('read_store');
    Hive.init(dir.path);
    await ReadStore.init();
    IncognitoMode.notifier.value = false;
  });
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('save/get round-trip, keyed per chapter', () async {
    final s = ReadStore();
    await s.save('js:m', 'show1', 'ch1', pos: 3, total: 20);
    expect(s.get('js:m', 'show1', 'ch1'), (pos: 3, total: 20));
    expect(s.get('js:m', 'show1', 'ch2'), isNull);
  });

  test(
    'chapter bookmarks survive reads and stay scoped to their profile',
    () async {
      var profile = 'first';
      final s = ReadStore(currentProfileId: () => profile);
      await s.setBookmarked('js:m', 'show1', 'ch1', bookmarked: true);
      expect(s.isBookmarked('js:m', 'show1', 'ch1'), isTrue);
      expect(s.get('js:m', 'show1', 'ch1'), isNull);
      expect(s.finished('js:m', 'show1', 'ch1'), isFalse);
      expect(s.isBookmarked('js:m', 'show2', 'ch1'), isFalse);

      await s.save('js:m', 'show1', 'ch1', pos: 3, total: 20);
      await s.setRead('js:m', 'show1', 'ch1', read: true);
      expect(s.isBookmarked('js:m', 'show1', 'ch1'), isTrue);

      profile = 'second';
      expect(s.isBookmarked('js:m', 'show1', 'ch1'), isFalse);
      profile = 'first';
      await s.setBookmarked('js:m', 'show1', 'ch1', bookmarked: false);
      expect(s.isBookmarked('js:m', 'show1', 'ch1'), isFalse);
      expect(s.get('js:m', 'show1', 'ch1'), (pos: 3, total: 20));
      expect(s.finished('js:m', 'show1', 'ch1'), isTrue);
    },
  );

  test('finished: manga last page', () async {
    final s = ReadStore();
    await s.save('js:m', 'show1', 'ch1', pos: 19, total: 20);
    expect(s.finished('js:m', 'show1', 'ch1'), isTrue);
    await s.save('js:m', 'show1', 'ch2', pos: 10, total: 20);
    expect(s.finished('js:m', 'show1', 'ch2'), isFalse);
  });

  test('finished: novel ≥95% scroll', () async {
    final s = ReadStore();
    await s.save('js:n', 'book', 'ch1', pos: 960, total: 1000);
    expect(s.finished('js:n', 'book', 'ch1'), isTrue);
  });

  test('incognito: save is a no-op while on', () async {
    final s = ReadStore();
    IncognitoMode.notifier.value = true;
    await s.save('js:m', 'show1', 'ch1', pos: 3, total: 20);
    expect(s.get('js:m', 'show1', 'ch1'), isNull);
    IncognitoMode.notifier.value = false;
  });
}
