import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/chapter_download.dart';
import 'package:watch_app/core/download/download_info.dart';
import 'package:watch_app/core/download/download_info_writer.dart';
import 'package:watch_app/core/download/download_record.dart';
import 'package:watch_app/core/mode/content_mode.dart';

DownloadRecord _rec(
  String id, {
  String? path,
  DownloadStatus status = DownloadStatus.done,
}) => DownloadRecord(
  id: id,
  sourceId: 's',
  showId: 'show',
  showTitle: 'Show',
  cover: 'https://img/cover',
  showUrl: '/show',
  episodeId: id,
  episodeUrl: '/$id',
  episodeTitle: id,
  episodeThumbnail: 'https://img/$id',
  category: 'sub',
  quality: 'best',
  status: status,
  filePath: path ?? '/storage/emulated/0/Download/Zangetsu/Show/$id.mp4',
  createdAt: 1,
);

const _dir = '/storage/emulated/0/Download/Zangetsu/Show/info';

void main() {
  late Directory tmp;
  late Map<String, String> disk; // path -> content
  late Set<String> written;
  late bool artFails;
  late bool putFails;
  late DownloadInfoWriter writer;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('info_writer_');
    disk = {};
    written = {};
    artFails = false;
    putFails = false;
    writer = DownloadInfoWriter(
      isWritten: written.contains,
      setWritten: (id, value) async =>
          value ? written.add(id) : written.remove(id),
      staging: () async => tmp,
      exists: (path) async => disk.containsKey(path),
      delete: (path) async => disk.remove(path),
      put:
          (
            staged,
            target, {
            required mediaPath,
            required nested,
            required mime,
          }) async {
            if (putFails) return false;
            disk[target] = await staged.readAsString();
            return true;
          },
      fetchArt: (url, headers) async {
        if (artFails) throw Exception('offline');
        final f = File('${tmp.path}/src_${url.hashCode}');
        return f.writeAsString(url);
      },
    );
  });
  tearDown(() => tmp.delete(recursive: true));

  Iterable<String> ending(String s) => disk.keys.where((k) => k.endsWith(s));

  test('writes one json, one poster and one thumbnail', () async {
    await writer.writeVideo(_rec('e1'));
    expect(disk.keys.toSet(), {
      '$_dir/${DownloadInfo.fileNameFor('e1')}',
      '$_dir/${DownloadInfo.artNameFor('https://img/cover')}',
      '$_dir/${DownloadInfo.artNameFor('https://img/e1')}',
    });
    expect(DownloadInfo.tryParse(disk[ending('.json').single]!)!.id, 'e1');
    expect(written, {'e1'});
  });

  test('json is still written when artwork fails', () async {
    artFails = true;
    await writer.writeVideo(_rec('e1'));
    expect(ending('.json'), hasLength(1));
    expect(ending('.zart'), isEmpty);
  });

  test('same poster is stored once for two episodes of a show', () async {
    await Future.wait([
      writer.writeVideo(_rec('e1')),
      writer.writeVideo(_rec('e2')),
    ]);
    expect(ending('.json'), hasLength(2));
    expect(ending('.zart'), hasLength(3));
  });

  test('skips files Android deletes on uninstall', () async {
    for (final path in [
      '/data/user/0/app/app_flutter/Zangetsu/Show/e1.mp4',
      '/storage/emulated/0/Android/data/app/files/Zangetsu/Show/e1.mp4',
    ]) {
      await writer.writeVideo(_rec('e1', path: path));
    }
    expect(disk, isEmpty);
    expect(written, isEmpty);
  });

  test('a novel writes into the show folder, not the chapter folder', () async {
    await writer.writeChapter(
      const ChapterDownload(
        id: 'n|/1',
        sourceId: 'n',
        showId: 's',
        showTitle: 'Show',
        chapterId: '1',
        chapterUrl: '/1',
        chapterTitle: 'Chapter 1',
        mode: ContentMode.novel,
        status: ChapterDownloadStatus.done,
        textPath:
            '/storage/emulated/0/Download/Zangetsu/Show/Chapter 1/text.html',
      ),
    );
    expect(disk.keys.single, '$_dir/${DownloadInfo.fileNameFor('n|/1')}');
    expect(
      DownloadInfo.tryParse(disk.values.single)!.mediaPath,
      'Chapter 1/text.html',
    );
  });

  test('backfill skips written ids and items that are not done', () async {
    written.add('e1');
    await writer.backfill([
      _rec('e1'),
      _rec('e2', status: DownloadStatus.failed),
      _rec('e3'),
    ], const []);
    expect(written, {'e1', 'e3'});
    expect(ending('.json'), hasLength(1));
  });

  test('a failed json write is retried by the next backfill', () async {
    putFails = true;
    await writer.backfill([_rec('e1')], const []);
    expect(written, isEmpty);
    putFails = false;
    await writer.backfill([_rec('e1')], const []);
    expect(written, {'e1'});
  });

  test('remove deletes the info and only the artwork it is given', () async {
    await writer.writeVideo(_rec('e1'));
    await writer.remove(
      'e1',
      _rec('e1').filePath,
      unusedArt: ['https://img/e1'],
    );
    expect(disk.keys, [
      '$_dir/${DownloadInfo.artNameFor('https://img/cover')}',
    ]);
    expect(written, isEmpty);
  });
}
