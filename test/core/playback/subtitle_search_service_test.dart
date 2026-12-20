import 'dart:io';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/subtitle_download_service.dart';
import 'package:watch_app/core/playback/subtitle_search_service.dart';

/// A Dio that answers by host and records every request.
Dio _fakeDio(
  List<RequestOptions> seen, {
  Map<String, dynamic>? os,
  Map<String, dynamic>? subdl,
}) {
  final dio = Dio();
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (o, h) {
        seen.add(o);
        final body = o.uri.host.contains('subdl') ? subdl : os;
        h.resolve(
          Response(requestOptions: o, data: body ?? {}, statusCode: 200),
        );
      },
    ),
  );
  return dio;
}

Map<String, dynamic> _osHit(int fileId, String release, {int downloads = 10}) =>
    {
      'id': '$fileId',
      'attributes': {
        'release': release,
        'language': 'en',
        'download_count': downloads,
        'files': [
          {'file_id': fileId, 'file_name': '$release.srt'},
        ],
      },
    };

class _FakePaths extends PathProviderPlatform with MockPlatformInterfaceMixin {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('subsearch');
    Hive.init(temp.path);
    await PlaybackPrefs.init();
    GetIt.I.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    await GetIt.I<PlaybackPrefs>().setSubtitleApiKey('os-key');
    await GetIt.I<PlaybackPrefs>().setSubDlApiKey('subdl-key');
  });
  tearDown(() async {
    await GetIt.I.reset();
    await Hive.close();
    await temp.delete(recursive: true);
  });

  test(
    'a series search asks for that episode by the show ids, and merges both sources',
    () async {
      final seen = <RequestOptions>[];
      final svc = SubtitleSearchService(
        dio: _fakeDio(
          seen,
          os: {
            'data': [
              _osHit(1, 'Show.S02E05.1080p'),
              _osHit(2, 'Show.S02E05.720p'),
            ],
          },
          subdl: {
            'subtitles': [
              {
                'release_name': 'Show S02E05',
                'language': 'EN',
                'url': '/subtitle/a.zip',
                'episode': 5,
              },
              {
                'release_name': 'Show full season',
                'language': 'EN',
                'url': '/subtitle/b.zip',
                'full_season': true,
              },
              {
                'release_name': 'Show S02E06',
                'language': 'EN',
                'url': '/subtitle/c.zip',
                'episode': 6,
              },
            ],
          },
        ),
      );

      final r = await svc.search(
        'Show',
        imdbId: 'tt123',
        isTv: true,
        season: 2,
        episode: 5,
      );

      final os = seen
          .firstWhere((o) => o.uri.host.contains('opensubtitles'))
          .queryParameters;
      expect(os['parent_imdb_id'], '123'); // show id, digits only
      expect(os['season_number'], 2);
      expect(os['episode_number'], 5);
      expect(os['type'], 'episode');
      expect(os.containsKey('imdb_id'), isFalse);
      // Season packs and other episodes are dropped; sources alternate.
      expect(r.map((e) => e.source).toList(), [
        SubtitleSource.openSubtitles,
        SubtitleSource.subDl,
        SubtitleSource.openSubtitles,
      ]);
      expect(
        r.where((e) => e.source == SubtitleSource.subDl).single.zipUrl,
        '/subtitle/a.zip',
      );
    },
  );

  test('one source failing does not hide the other', () async {
    final dio = Dio();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (o, h) {
          if (o.uri.host.contains('opensubtitles')) {
            h.reject(
              DioException(
                requestOptions: o,
                type: DioExceptionType.connectionError,
              ),
            );
          } else {
            h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: {
                  'subtitles': [
                    {
                      'release_name': 'Movie',
                      'language': 'EN',
                      'url': '/subtitle/m.zip',
                    },
                  ],
                },
              ),
            );
          }
        },
      ),
    );
    final r = await SubtitleSearchService(dio: dio).search('Movie', tmdbId: 7);
    expect(r.single.source, SubtitleSource.subDl);
  });

  test('a single-source search never calls the other source', () async {
    final seen = <RequestOptions>[];
    final svc = SubtitleSearchService(
      dio: _fakeDio(
        seen,
        os: {
          'data': [_osHit(1, 'Movie.1080p')],
        },
        subdl: {'subtitles': []},
      ),
    );
    final r = await svc.search(
      'Movie',
      tmdbId: 7,
      sources: {SubtitleSource.openSubtitles},
    );
    expect(r.single.source, SubtitleSource.openSubtitles);
    expect(seen.any((o) => o.uri.host.contains('subdl')), isFalse);
  });

  test(
    'SubDL: an SRT named .txt is accepted, and a missing file says so',
    () async {
      const srt = '1\n00:00:01,000 --> 00:00:02,000\nHello\n';
      final zip = ZipEncoder().encode(
        Archive()..addFile(ArchiveFile.bytes('movie.txt', srt.codeUnits)),
      );
      final dio = Dio();
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            if (o.uri.path.contains('gone')) {
              h.reject(
                DioException(
                  requestOptions: o,
                  response: Response(requestOptions: o, statusCode: 404),
                  type: DioExceptionType.badResponse,
                ),
              );
            } else {
              h.resolve(
                Response(requestOptions: o, data: zip, statusCode: 200),
              );
            }
          },
        ),
      );
      PathProviderPlatform.instance = _FakePaths(temp.path);
      final dl = SubtitleDownloadService(dio: dio);
      final path = await dl.fetchSubDl('/subtitle/ok.zip');
      expect(path, endsWith('.srt'));
      expect(File(path!).readAsStringSync(), contains('-->'));

      expect(await dl.fetchSubDl('/subtitle/gone.zip'), isNull);
      expect(dl.lastDownloadStatus, 404);
    },
  );
}
