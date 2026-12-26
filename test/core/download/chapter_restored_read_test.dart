import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/download/cbz_image.dart';
import 'package:watch_app/core/download/chapter_download.dart';
import 'package:watch_app/core/download/chapter_download_store.dart';
import 'package:watch_app/core/download/document_cache.dart';
import 'package:watch_app/core/mode/content_mode.dart';

String _uri(String path) =>
    'content://docs/tree/t/document/${Uri.encodeComponent('primary:$path')}';

ChapterDownload _manga(int n) => ChapterDownload(
  id: 'm|$n',
  sourceId: 'm',
  showId: 's',
  showTitle: 'Show',
  chapterId: '$n',
  chapterUrl: '/$n',
  chapterTitle: 'c$n',
  mode: ContentMode.manga,
  status: ChapterDownloadStatus.done,
  archivePath: _uri('Show/c$n.cbz'),
);

final _novel = ChapterDownload(
  id: 'n|1',
  sourceId: 'n',
  showId: 's',
  showTitle: 'Show',
  chapterId: '1',
  chapterUrl: '/1',
  chapterTitle: 'n1',
  mode: ContentMode.novel,
  status: ChapterDownloadStatus.done,
  textPath: _uri('Show/n1/text.html'),
  pagePaths: [_uri('Show/n1/img_0.jpg')],
);

void main() {
  late Directory tmp;
  late Map<String, List<int>> docs;
  late List<String> copies;
  late List<String> deleted;
  late DocumentCache cache;
  late ChapterDownloadStore store;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('restored_');
    Hive.init('${tmp.path}/hive');
    await Hive.openBox<Map>(ChapterDownloadStore.boxName);
    final zip = ZipEncoder().encode(
      Archive()
        ..addFile(ArchiveFile('001.jpg', 1, [1]))
        ..addFile(ArchiveFile('002.jpg', 1, [2])),
    );
    docs = {
      for (var i = 1; i <= 4; i++) _uri('Show/c$i.cbz'): zip,
      _uri('Show/n1/text.html'): utf8.encode('<img src="img_0.jpg">'),
      _uri('Show/n1/img_0.jpg'): [9],
    };
    copies = [];
    deleted = [];
    cache = DocumentCache(
      root: () async => Directory('${tmp.path}/cache'),
      copy: (uri, to) async {
        final bytes = docs[uri];
        if (bytes == null) return false;
        copies.add(uri);
        await File(to).writeAsBytes(bytes);
        return true;
      },
      keep: 2,
    );
    store = ChapterDownloadStore(
      documents: cache,
      deleteDocument: (uri) async => deleted.add(uri),
      appStorage: () async => Directory('${tmp.path}/app'),
    );
  });
  tearDown(() async {
    releaseCbz();
    await Hive.close();
    await tmp.delete(recursive: true);
  });

  test('restored cbz opens as cbz page urls from the cache', () async {
    final pages = await store.localPages(_manga(1));
    expect(pages, hasLength(2));
    final page = CbzImage.tryParse(pages.first)!;
    expect(page.archivePath, startsWith(tmp.path));
    expect(await readCbzArchiveEntry(page.archivePath, 1), [2]);
  });

  test('restored novel returns html and a folder holding its images', () async {
    expect(await store.localText(_novel), '<img src="img_0.jpg">');
    final folder = await store.localFolder(_novel);
    expect(await File('$folder/img_0.jpg').readAsBytes(), [9]);
  });

  test('opening the same chapter again does not copy again', () async {
    await store.localPages(_manga(1));
    await store.localPages(_manga(1));
    expect(copies, hasLength(1));
  });

  test('keeps only the most recent chapters', () async {
    for (var i = 1; i <= 4; i++) {
      await store.localPages(_manga(i));
      // File times can be as coarse as a second on some filesystems.
      final used = File('${(await cache.folder('m|$i')).path}/.used');
      await used.setLastModified(DateTime(2026, 1, 1, 0, i));
    }
    expect(await (await cache.folder('m|1')).exists(), isFalse);
    expect(await (await cache.folder('m|2')).exists(), isFalse);
    expect(await (await cache.folder('m|3')).exists(), isTrue);
    expect(await (await cache.folder('m|4')).exists(), isTrue);
  });

  test('returns no pages when the copy fails', () async {
    docs.clear();
    expect(await store.localPages(_manga(1)), isEmpty);
    expect(await store.localText(_novel), isNull);
  });

  test('removing a restored chapter deletes its documents and cache', () async {
    await store.put(_novel);
    await store.localText(_novel);
    await store.remove(_novel.id);
    expect(deleted.toSet(), {
      _novel.textPath,
      ..._novel.pagePaths,
      _uri('Show/n1'), // its own folder, not the show's
    });
    expect(await (await cache.folder(_novel.id)).exists(), isFalse);
    expect(store.get(_novel.id), isNull);
  });

  test('a removed chapter is not listed when read during removal', () async {
    await store.put(_manga(1));
    // A screen can rebuild at any point while the files are being deleted.
    final busy = ChapterDownloadStore(
      documents: cache,
      deleteDocument: (_) async => store.all(),
      appStorage: () async => Directory('${tmp.path}/app'),
    );
    store = busy;
    await busy.remove('m|1');
    expect(busy.all(), isEmpty);
  });

  test('pruning drops only finished chapters whose file is gone', () async {
    final gone = _manga(1);
    final pruned = ChapterDownloadStore(
      documents: cache,
      isGone: (path) async => path == gone.archivePath,
    );
    await pruned.putAll([
      gone,
      _manga(2),
      _novel,
      _manga(3).copyWith(
        status: ChapterDownloadStatus.failed,
        archivePath: gone.archivePath,
      ),
    ]);
    await pruned.pruneMissing();
    expect(pruned.all().map((c) => c.id).toSet(), {'m|2', 'n|1', 'm|3'});
  });

  test('pruning keeps a chapter saved again while it was checking', () async {
    late final ChapterDownloadStore busy;
    busy = ChapterDownloadStore(
      documents: cache,
      isGone: (_) async {
        await busy.put(_manga(1).copyWith(archivePath: '/new.cbz'));
        return true;
      },
    );
    await busy.put(_manga(1));
    await busy.pruneMissing();
    expect(busy.get('m|1')?.archivePath, '/new.cbz');
  });

  test('knows which drive a file is on', () {
    String? of(String p) => ChapterDownloadStore.volumeOf(p);
    expect(of('/storage/emulated/0/Download/a.cbz'), '/storage/emulated/0');
    expect(of('/storage/1A2B-3C4D/x/a.cbz'), '/storage/1A2B-3C4D');
    expect(of('/var/mobile/Documents/a.cbz'), isNull);
  });

  test('a restore replaces nothing that is still readable', () async {
    expect(await store.wantsRestored('m|1'), isTrue);
    final file = await File('${tmp.path}/c.cbz').writeAsBytes([1]);
    await store.put(_manga(1).copyWith(archivePath: file.path));
    expect(await store.wantsRestored('m|1'), isFalse);
    await file.delete();
    expect(await store.wantsRestored('m|1'), isTrue);
  });
}
