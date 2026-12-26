import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/chapter_download.dart';
import 'package:watch_app/core/download/chapter_download_store.dart';
import 'package:watch_app/core/download/download_folder_importer.dart';
import 'package:watch_app/core/download/download_info.dart';
import 'package:watch_app/core/download/download_manager.dart';
import 'package:watch_app/core/download/download_record.dart';
import 'package:watch_app/core/mode/content_mode.dart';

class _Videos extends Fake implements DownloadManager {
  final records = <String, DownloadRecord>{};
  final busy = <String>{};
  @override
  Future<bool> wantsRestored(String id) async =>
      !busy.contains(id) && !records.containsKey(id);
  @override
  void addRestored(List<DownloadRecord> list) {
    for (final r in list) {
      records[r.id] = r;
    }
  }
}

class _Chapters extends Fake implements ChapterDownloadStore {
  final records = <String, ChapterDownload>{};
  @override
  Future<bool> wantsRestored(String id) async => !records.containsKey(id);
  @override
  Future<void> putAll(List<ChapterDownload> ds) async {
    for (final d in ds) {
      records[d.id] = d;
    }
  }
}

DownloadRecord _video(String id, {String quality = 'best'}) => DownloadRecord(
  id: id,
  sourceId: 's',
  showId: 'show',
  showTitle: 'Show',
  cover: 'https://img/cover',
  showUrl: '/show',
  episodeId: id,
  episodeUrl: '/$id',
  episodeTitle: id,
  category: 'sub',
  quality: quality,
  createdAt: 1,
  subtitles: const [
    OfflineSubtitle(
      lang: 'en',
      label: 'English',
      path: '/x/en.srt',
      publicPath: '/Download/Zangetsu/Show/e1.en.srt',
      isDefault: true,
    ),
  ],
);

ChapterDownload _chapter(String id, ContentMode mode) => ChapterDownload(
  id: id,
  sourceId: 'm',
  showId: 's',
  showTitle: 'Show',
  chapterId: id,
  chapterUrl: '/$id',
  chapterTitle: id,
  mode: mode,
  status: ChapterDownloadStatus.done,
  pageCount: 9,
);

String _name(String id) => DownloadInfo.fileNameFor(id);

void main() {
  late Directory tmp;
  late Map<String, String> tree; // relative path -> content
  late _Videos videos;
  late _Chapters chapters;
  late Map<String, String> art;
  late List<String> marked;
  late DownloadFolderImporter importer;

  String uri(String path) =>
      'content://docs/tree/t/document/${Uri.encodeComponent('primary:$path')}';

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('importer_');
    videos = _Videos();
    chapters = _Chapters();
    art = {};
    marked = [];
    tree = {};
    importer = DownloadFolderImporter(
      videos: videos,
      chapters: chapters,
      scan: (_) async => [
        for (final e in tree.entries)
          (uri: uri(e.key), path: e.key, size: e.value.length, modified: 0),
      ],
      copy: (from, to) async {
        final path = Uri.decodeComponent(
          from.split('/').last,
        ).substring('primary:'.length);
        final content = tree[path];
        if (content == null) return false;
        await File(to).writeAsString(content);
        return true;
      },
      cacheArt: (url, bytes) async => art[url] = utf8.decode(bytes),
      markWritten: (id) async => marked.add(id),
      documents: () async => tmp,
      staging: () async => tmp,
    );
  });
  tearDown(() => tmp.delete(recursive: true));

  void addVideo(String id, {String root = '', int savedAt = 1, String? q}) {
    tree['${root}Show/$id.mp4'] = 'video';
    tree['${root}Show/info/${_name(id)}'] = DownloadInfo.video(
      _video(id, quality: q ?? 'best'),
      mediaPath: '$id.mp4',
      savedAt: savedAt,
    ).encode();
  }

  test('restores a video with cover, source, size and content uri', () async {
    addVideo('e1');
    tree['Show/info/${DownloadInfo.artNameFor('https://img/cover')}'] = 'JPG';
    final result = await importer.importFrom('t');
    expect(result, (episodes: 1, chapters: 0, other: 0));
    final r = videos.records['e1']!;
    expect(r.status, DownloadStatus.done);
    expect(r.progress, 1);
    expect(r.filePath, uri('Show/e1.mp4'));
    expect(r.sourceId, 's');
    expect(r.bytesTotal, 5);
    expect(art, {'https://img/cover': 'JPG'});
    expect(marked, ['e1']);
  });

  test('restores manga archivePath and novel textPath', () async {
    tree['Show/c1.cbz'] = 'zip';
    tree['Show/info/${_name('c1')}'] = DownloadInfo.chapter(
      _chapter('c1', ContentMode.manga),
      mediaPath: 'c1.cbz',
      savedAt: 1,
    ).encode();
    tree['Show/n1/text.html'] = '<p>';
    tree['Show/n1/img_0.jpg'] = 'img';
    tree['Show/info/${_name('n1')}'] = DownloadInfo.chapter(
      _chapter('n1', ContentMode.novel),
      mediaPath: 'n1/text.html',
      savedAt: 1,
    ).encode();
    final result = await importer.importFrom('t');
    expect(result, (episodes: 0, chapters: 2, other: 0));
    expect(chapters.records['c1']!.archivePath, uri('Show/c1.cbz'));
    expect(chapters.records['c1']!.status, ChapterDownloadStatus.done);
    expect(chapters.records['c1']!.pageCount, 9);
    expect(chapters.records['n1']!.textPath, uri('Show/n1/text.html'));
    expect(chapters.records['n1']!.pagePaths, [uri('Show/n1/img_0.jpg')]);
  });

  test('works from Zangetsu, its parent and a single show folder', () async {
    for (final root in ['', 'Zangetsu/']) {
      tree.clear();
      videos.records.clear();
      addVideo('e1', root: root);
      expect((await importer.importFrom('t')).episodes, 1, reason: root);
    }
    tree = {
      for (final e in tree.entries)
        e.key.replaceFirst('Zangetsu/Show/', ''): e.value,
    };
    videos.records.clear();
    expect((await importer.importFrom('t')).episodes, 1);
    expect(videos.records['e1']!.filePath, uri('e1.mp4'));
  });

  test('choosing the folder twice adds nothing the second time', () async {
    addVideo('e1');
    await importer.importFrom('t');
    final first = videos.records['e1'];
    expect((await importer.importFrom('t')).episodes, 1);
    expect(videos.records['e1'], same(first));
  });

  test('skips info whose media is missing', () async {
    addVideo('e1');
    tree.remove('Show/e1.mp4');
    expect((await importer.importFrom('t')).episodes, 0);
    expect(videos.records, isEmpty);
  });

  test('one broken info file does not stop the others', () async {
    tree['Show/info/${'0' * 40}.json'] = '{oops';
    addVideo('e1');
    expect((await importer.importFrom('t')).episodes, 1);
  });

  test('uses the newest savedAt when an id appears twice', () async {
    addVideo('e1', savedAt: 5, q: 'new');
    tree['Show/info/copy (1).json'] = DownloadInfo.video(
      _video('e1', quality: 'old'),
      mediaPath: 'e1.mp4',
      savedAt: 2,
    ).encode();
    expect((await importer.importFrom('t')).episodes, 1);
    expect(videos.records['e1']!.quality, 'new');
  });

  test('leaves an active download with the same id alone', () async {
    addVideo('e1');
    videos.busy.add('e1');
    await importer.importFrom('t');
    expect(videos.records, isEmpty);
  });

  test('copies subtitles to private storage and keeps their labels', () async {
    addVideo('e1');
    tree['Show/e1.en.srt'] = 'hello';
    final result = await importer.importFrom('t');
    expect(result.other, 0);
    final sub = videos.records['e1']!.subtitles.single;
    expect((sub.lang, sub.label, sub.isDefault), ('en', 'English', true));
    expect(sub.path, startsWith(tmp.path));
    expect(await File(sub.path).readAsString(), 'hello');
    expect(sub.publicPath, uri('Show/e1.en.srt'));
  });

  test('finds subtitles left in the show folder below the video', () async {
    addVideo('e1');
    tree
      ..['e1.mp4'] = tree.remove('Show/e1.mp4')!
      ..['info/e1.json'] = tree.remove(
        tree.keys.firstWhere((k) => k.endsWith('.json')),
      )!
      ..['Show/e1.en.srt'] = 'hello';
    await importer.importFrom('t');
    final sub = videos.records['e1']!.subtitles.single;
    expect(sub.publicPath, uri('Show/e1.en.srt'));
  });

  test('counts media without info as other', () async {
    addVideo('e1');
    tree['Show/info/x.zart'] = 'art';
    tree['Show/mine.mkv'] = 'v';
    tree['Comics/a.cbz'] = 'z';
    tree['Comics/readme.txt'] = 't';
    expect((await importer.importFrom('t')).other, 2);
  });
}
