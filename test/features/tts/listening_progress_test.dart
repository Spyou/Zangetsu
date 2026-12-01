import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/reading/read_store.dart';

void main() {
  test(
    'sentence progress coexists with visual progress and manual marks',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'listening-progress',
      );
      Hive.init(directory.path);
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      await ReadStore.init();
      final store = ReadStore();

      await store.save('source', 'novel', 'chapter', pos: 130, total: 1000);
      expect(store.sentenceIndex('source', 'novel', 'chapter'), isNull);
      await store.save(
        'source',
        'novel',
        'chapter',
        pos: 250,
        total: 1000,
        sentenceIndex: 8,
      );
      await store.setRead('source', 'novel', 'chapter', read: true);
      await store.save('source', 'novel', 'chapter', pos: 300, total: 1000);
      expect(store.sentenceIndex('source', 'novel', 'chapter'), 8);
      expect(store.get('source', 'novel', 'chapter')?.pos, 300);
      expect(store.finished('source', 'novel', 'chapter'), isTrue);
      await store.setRead('source', 'novel', 'chapter', read: false);
      expect(store.sentenceIndex('source', 'novel', 'chapter'), isNull);
    },
  );
}
