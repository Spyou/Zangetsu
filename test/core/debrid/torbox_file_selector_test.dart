import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/debrid/torbox_api_client.dart';
import 'package:watch_app/core/debrid/torbox_file_selector.dart';

void main() {
  const video = TorboxFile(17, 'Season/Show.S01E01.mkv', 300);
  const second = TorboxFile(45, 'Season/Show.S01E02.mkv', 100);
  const sample = TorboxFile(48, 'Sample/Show.S01E02.mkv', 900);
  const trailer = TorboxFile(50, 'Show.trailer.mp4', 900);
  const extras = TorboxFile(53, 'Extras/Interview.webm', 800);
  const artwork = TorboxFile(94, 'cover.jpg', 1000);
  const files = [artwork, video, second, sample, trailer, extras];

  test('uses the original file position before filename or episode hints', () {
    expect(
      selectTorboxFile(
        files,
        fileIndex: 1,
        filenameHint: second.name,
        season: 1,
        episode: 2,
      ),
      video,
    );
    expect(
      selectTorboxFile(files, fileIndex: 0, season: 1, episode: 2),
      second,
    );
    expect(
      selectTorboxFile(files, fileIndex: 7, season: 1, episode: 2),
      second,
    );
    expect(selectTorboxFile([second, video], fileIndex: 0), second);
  });

  test('matches exact basenames and normalizes punctuation and ampersands', () {
    const target = TorboxFile(
      5,
      'Root/Film A & B (2025).MKV',
      100,
      shortName: 'Alt.Release-Name.MKV',
    );
    expect(
      selectTorboxFile([
        video,
        target,
      ], filenameHint: r'C:\release\Film A & B (2025).mkv'),
      target,
    );
    expect(
      selectTorboxFile([video, target], filenameHint: 'Film.A.and.B.2025.mp4'),
      target,
    );
    expect(
      selectTorboxFile([video, target], filenameHint: 'Alt Release Name'),
      target,
    );
  });

  test('selects matching episodes in season packs and anime releases', () {
    const wrongSeason = TorboxFile(70, 'Show.S02E02.mkv', 700);
    const xStyle = TorboxFile(71, 'Show.2x03.m4v', 40);
    const anime = TorboxFile(72, '[Group] Anime - 02v2 [1080p].mkv', 40);
    const largerAnime = TorboxFile(73, '[Group] Anime - 03.mkv', 60);
    expect(
      selectTorboxFile([...files, wrongSeason], season: 1, episode: 2),
      second,
    );
    expect(selectTorboxFile([...files, xStyle], season: 2, episode: 3), xStyle);
    expect(selectTorboxFile([largerAnime, anime], episode: 2), anime);
  });

  test('ignores extras and non-video and falls back to largest main video', () {
    expect(
      selectTorboxFile(files, fileIndex: 3, filenameHint: trailer.name),
      video,
    );
    expect(
      selectTorboxFile(files, filenameHint: 'missing', episode: 100),
      video,
    );
    expect(selectTorboxFile([artwork, sample]), sample);
    expect(selectTorboxFile([artwork]), isNull);
  });
}
