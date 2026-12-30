import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/backup/library_backup.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/reading/chapter_nav.dart';
import 'package:watch_app/core/reading/read_store.dart';

void main() {
  late Directory dir;
  var profile = 'default';
  late ReadStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('page_marks');
    Hive.init(dir.path);
    await ReadStore.init();
    profile = 'default';
    store = ReadStore(currentProfileId: () => profile);
  });
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('added, listed per title, and removed', () async {
    await store.addPageMark('s', 'a', 'c1', at: 3, of: 20);
    await store.addPageMark('s', 'a', 'c2', at: 420, of: 1000, text: 'Hello');
    await store.addPageMark('s', 'other', 'c1', at: 1, of: 9);

    final marks = store.pageMarks('s', 'a')
      ..sort((a, b) => a.at.compareTo(b.at));
    expect(
      [for (final m in marks) (m.chapterId, m.at, m.of, m.text)],
      [('c1', 3, 20, ''), ('c2', 420, 1000, 'Hello')],
    );
    await store.removePageMark(marks.first);
    expect(store.pageMarks('s', 'a').single.chapterId, 'c2');
    expect(store.pageMarks('s', 'other'), hasLength(1));
  });

  test('never counts as reading', () async {
    // Last page of the chapter: as a position, this would be "finished".
    await store.addPageMark('s', 'a', 'c1', at: 19, of: 20);
    expect(store.finishedSummary().count, 0);
    expect(store.finished('s', 'a', 'c1'), isFalse);
    expect(store.get('s', 'a', 'c1'), isNull);
  });

  test('stays with its profile', () async {
    await store.addPageMark('s', 'a', 'c1', at: 1, of: 20);
    profile = 'kid';
    expect(store.pageMarks('s', 'a'), isEmpty);
  });

  test('survives a backup and restore', () async {
    await store.addPageMark('s', 'a', 'c1', at: 7, of: 20, text: 'Line');
    final data = LibraryBackup().build();
    await Hive.box<Map>(ReadStore.boxName).clear();
    await LibraryBackup().merge(data);
    final m = store.pageMarks('s', 'a').single;
    expect((m.chapterId, m.at, m.of, m.text), ('c1', 7, 20, 'Line'));
  });

  test('chapterNameOnly drops only this chapter\'s number', () {
    String? name(String title, double number) => chapterNameOnly([
      Episode(id: 'x', title: title, url: 'u', number: number),
    ], 0);
    expect(name('Chapter 21: The Bell', 21), 'The Bell');
    expect(name('Ch. 021 - The Bell', 21), 'The Bell');
    expect(name('Vol. 3 Chapter 21 The Bell', 21), 'The Bell');
    expect(name('21. The Bell', 21), 'The Bell');
    expect(name('Chapter 10.5: Extra', 10.5), 'Extra');
    expect(name('Chapter 21', 21), isNull);
    expect(name('The Bell', 21), 'The Bell');
    expect(name('7 Days', 7), '7 Days');
    expect(name('Chapter 210', 21), 'Chapter 210');
    expect(name('Chapter 21.5', 21), 'Chapter 21.5');
    expect(name('Chapter 10 Years Later', 4), 'Chapter 10 Years Later');
  });
}
