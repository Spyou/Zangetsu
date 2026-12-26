import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/download/local_videos.dart';

Map<String, Object?> _row(int id, String path, {int size = 10}) => {
  'uri': 'content://media/external/video/media/$id',
  'path': path,
  'size': size,
  'durationMs': 61000,
  'modified': id,
};

LocalVideoLibrary _library(
  List<Object?> rows, {
  List<String> downloaded = const [],
}) => LocalVideoLibrary(
  downloaded: () => downloaded,
  query: () async => rows,
  access: ({required ask}) async => LocalVideoAccess.all,
);

void main() {
  test('groups videos by folder', () async {
    final folders = await _library([
      _row(1, '/storage/emulated/0/Movies/b.mp4'),
      _row(2, '/storage/emulated/0/DCIM/Camera/a.mp4', size: 5),
      _row(3, '/storage/emulated/0/Movies/a.mkv'),
    ]).folders();
    expect(folders.map((f) => f.name), ['Movies', 'Camera']);
    expect(folders.first.videos.map((v) => v.name), ['b.mp4', 'a.mkv']);
    expect(folders.first.size, 20);
  });

  test('two folders with the same name stay apart', () async {
    final folders = await _library([
      _row(1, '/storage/emulated/0/A/Clips/a.mp4'),
      _row(2, '/storage/emulated/0/B/Clips/b.mp4'),
    ]).folders();
    expect(folders, hasLength(2));
  });

  test('leaves out what is already in Episodes', () async {
    final folders = await _library(
      [
        _row(1, '/storage/emulated/0/Download/Zangetsu/Show/1.mp4'),
        _row(2, '/storage/emulated/0/Movies/Show/2.mp4'),
        _row(3, '/storage/1A2B-3C4D/Show/3.mp4'),
        _row(4, '/storage/emulated/0/Movies/Show/mine.mp4'),
      ],
      downloaded: [
        '/storage/emulated/0/Download/Zangetsu/Show/1.mp4',
        'content://com.android.externalstorage.documents/tree/'
            'primary%3AMovies/document/primary%3AMovies%2FShow%2F2.mp4',
        'content://com.android.externalstorage.documents/tree/'
            '1A2B-3C4D%3AShow/document/1A2B-3C4D%3AShow%2F3.mp4',
      ],
    ).folders();
    expect(folders.single.videos.map((v) => v.name), ['mine.mp4']);
  });

  test('skips rows it cannot use', () async {
    final folders = await _library([
      null,
      {'uri': 'content://x/1'},
      {'uri': 'content://x/2', 'path': 'loose.mp4'},
    ]).folders();
    expect(folders, isEmpty);
  });

  test('the top of a drive has a readable name', () {
    String name(String path) => LocalVideoFolder(path, const []).name;
    expect(name('/storage/emulated/0'), 'Internal storage');
    expect(name('/storage/1A2B-3C4D'), 'SD card');
    expect(name('/storage/emulated/0/Movies'), 'Movies');
  });
}
