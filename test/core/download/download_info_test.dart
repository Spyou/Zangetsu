import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/chapter_download.dart';
import 'package:watch_app/core/download/download_info.dart';
import 'package:watch_app/core/download/download_record.dart';
import 'package:watch_app/core/mode/content_mode.dart';

const _video = DownloadRecord(
  id: 'src_show_1',
  sourceId: 'src',
  showId: 'show',
  showTitle: 'Silver Harbor',
  cover: 'https://img/cover.jpg',
  coverHeaders: {'Cookie': 'secret'},
  showUrl: '/show',
  episodeId: '1',
  episodeUrl: '/show/1',
  episodeNumber: 1,
  episodeTitle: 'Pilot',
  episodeThumbnail: 'https://img/1.jpg',
  category: 'sub',
  quality: '1080p',
  status: DownloadStatus.done,
  progress: 1,
  bytesTotal: 99,
  filePath: '/storage/emulated/0/Download/Zangetsu/Silver_Harbor/E1.mp4',
  supersededPath: '/old/path.mp4',
  error: 'boom',
  malId: 42,
  subtitles: [
    OfflineSubtitle(
      lang: 'en',
      label: 'English',
      path: '/private/en.vtt',
      publicPath:
          '/storage/emulated/0/Download/Zangetsu/Silver_Harbor/E1.en.srt',
      isDefault: true,
    ),
    OfflineSubtitle(lang: 'fr', path: '/private/fr.vtt'),
  ],
  createdAt: 7,
);

const _chapter = ChapterDownload(
  id: 'm|/c/1',
  sourceId: 'm',
  showId: 's',
  showTitle: 'Paper Foxes',
  chapterId: 'c1',
  chapterUrl: '/c/1',
  chapterTitle: 'Chapter 1',
  mode: ContentMode.manga,
  status: ChapterDownloadStatus.done,
  pageCount: 20,
  number: 1.5,
  archivePath:
      '/storage/emulated/0/Download/Zangetsu/Paper Foxes/Chapter 1.cbz',
  createdAt: 8,
);

String _with(String raw, void Function(Map<String, dynamic>) change) {
  final m = jsonDecode(raw) as Map<String, dynamic>;
  change(m);
  return jsonEncode(m);
}

void main() {
  final video = DownloadInfo.video(_video, mediaPath: 'E1.mp4', savedAt: 5);
  final chapter = DownloadInfo.chapter(
    _chapter,
    mediaPath: 'Chapter 1.cbz',
    savedAt: 6,
  );

  test('video round trip keeps show, episode, source, cover and malId', () {
    final back = DownloadInfo.tryParse(video.encode())!;
    expect(back.kind, DownloadInfoKind.video);
    expect(back.mediaPath, 'E1.mp4');
    expect(back.savedAt, 5);
    final r = DownloadRecord.fromMap(back.record);
    expect(r.id, _video.id);
    expect(r.sourceId, 'src');
    expect(r.showTitle, 'Silver Harbor');
    expect(r.episodeTitle, 'Pilot');
    expect(r.cover, _video.cover);
    expect(r.episodeThumbnail, _video.episodeThumbnail);
    expect(r.malId, 42);
    expect(back.subtitles, [
      (lang: 'en', label: 'English', isDefault: true, file: 'E1.en.srt'),
    ]);
  });

  test('chapter round trip keeps mode, number, pageCount and mediaPath', () {
    final back = DownloadInfo.tryParse(chapter.encode())!;
    expect(back.kind, DownloadInfoKind.chapter);
    expect(back.mediaPath, 'Chapter 1.cbz');
    final c = ChapterDownload.fromJson(back.record)!;
    expect(c.mode, ContentMode.manga);
    expect(c.number, 1.5);
    expect(c.pageCount, 20);
    expect(c.id, _chapter.id);
  });

  test('never writes private fields', () {
    for (final raw in [video.encode(), chapter.encode()]) {
      for (final word in [
        'coverHeaders',
        'secret',
        'error',
        'filePath',
        'supersededPath',
        'archivePath',
        'textPath',
        'pagePaths',
        '/private',
        '/storage',
      ]) {
        expect(raw, isNot(contains(word)));
      }
    }
  });

  test('rejects bad input', () {
    final raw = video.encode();
    for (final bad in [
      '',
      '{',
      '[]',
      _with(raw, (m) => (m['record'] as Map).remove('id')),
      _with(raw, (m) => m['version'] = 2),
      _with(raw, (m) => m['mediaPath'] = '/etc/passwd'),
      _with(raw, (m) => m['mediaPath'] = '../other/E1.mp4'),
      _with(raw, (m) => (m['subtitles'] as List).first['file'] = '../x.srt'),
      _with(raw, (m) => (m['record'] as Map)['showTitle'] = 12),
    ]) {
      expect(DownloadInfo.tryParse(bad), isNull, reason: bad);
    }
  });

  test('file names are stable and safe', () {
    expect(DownloadInfo.fileNameFor('a|/b'), matches(r'^[0-9a-f]{40}\.json$'));
    expect(DownloadInfo.artNameFor('u'), matches(r'^[0-9a-f]{40}\.zart$'));
  });

  test('locates the show folder from plain and document paths', () {
    expect(DownloadInfo.locate(_video.filePath!), (
      show: 'Silver_Harbor',
      media: 'E1.mp4',
    ));
    expect(
      DownloadInfo.locate(
        '/storage/emulated/0/Download/Zangetsu/My Novel/Chapter 1/text.html',
        nested: true,
      ),
      (show: 'My Novel', media: 'Chapter 1/text.html'),
    );
    expect(
      DownloadInfo.locate(
        'content://com.android.externalstorage.documents/tree/'
        'primary%3AMovies/document/primary%3AMovies%2FShow%2FE1.mp4',
      ),
      (show: 'Show', media: 'E1.mp4'),
    );
  });
}
