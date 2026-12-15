import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/debrid/torbox_api_client.dart';
import 'package:watch_app/core/debrid/torbox_instant_service.dart';
import 'package:watch_app/core/debrid/torbox_prefs.dart';

import 'package:watch_app/core/logging/app_logger.dart';
import 'package:watch_app/core/stremio/stremio_link_session.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/core/stremio/stremio_torbox.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

String _hash(int n) => n.toRadixString(16).padLeft(40, '0');

TorboxStream _stream(int hash) => (
  hash: _hash(hash),
  fileIndex: 0,
  filenameHint: null,
  season: 1,
  episode: 2,
);

StremioLinkChoice _choice(
  String label,
  String title,
  String description, {
  int? videoSize,
}) => StremioLinkChoice(
  installationId: 'fixture',
  ref: const StremioRef(
    installationId: 'fixture',
    type: 'movie',
    itemId: 'tt1',
  ),
  label: label,
  stream: StremioStream(
    kind: StremioStreamKind.direct,
    name: title,
    description: description,
    videoSize: videoSize,
  ),
);

class _Api extends TorboxApiClient {
  int creates = 0;
  int links = 0;
  int checks = 0;
  int lists = 0;
  Completer<void>? releaseCreate;
  TorboxFailure? failure;

  @override
  Future<TorboxAccount?> validateApiKey(String apiKey) async =>
      apiKey == 'invalid' ? null : (email: 'example@example.com', plan: 1);

  @override
  Future<Set<String>> checkCached(String apiKey, List<String> hashes) async {
    checks++;
    if (failure case final error?) throw error;
    return hashes.where((hash) => hash != _hash(2)).toSet();
  }

  @override
  Future<int> createTorrent(
    String apiKey,
    String magnet, {
    bool addOnlyIfCached = true,
  }) async {
    creates++;
    expect(addOnlyIfCached, isTrue);
    expect(magnet, startsWith('magnet:?xt=urn:btih:'));
    if (failure case final error?) throw error;
    await releaseCreate?.future;
    return 3;
  }

  @override
  Future<List<TorboxFile>> getTorrent(String apiKey, int torrentId) async {
    lists++;
    return const [TorboxFile(7, 'Show.S01E02.mkv', 10)];
  }

  @override
  Future<String> requestDownloadLink(
    String apiKey, {
    required int torrentId,
    required int fileId,
  }) async {
    expect(torrentId, 3);
    expect(fileId, 7);
    return 'https://cdn.example/video/${++links}';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late TorboxInstantService service;
  late TorboxPrefs prefs;
  late Box<dynamic> box;
  late _Api api;
  late DateTime now;

  setUp(() async {
    AppLogger.instance.clearForTest();
    directory = await Directory.systemTemp.createTemp('torbox-test-');
    Hive.init(directory.path);
    FlutterSecureStorage.setMockInitialValues({});
    box = await Hive.openBox<dynamic>(TorboxPrefs.boxName);
    prefs = TorboxPrefs(box);
    api = _Api();
    now = DateTime(2026);
    service = TorboxInstantService(prefs, api: api, now: () => now);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  test('resolves a 201 queued torrent through mylist and requestdl', () async {
    const key = 'fixture-private-token';
    final dio = Dio();
    var lists = 0;
    var linkCalls = 0;
    addTearDown(dio.close);
    final realClient = TorboxApiClient(dio: dio);
    final realService = TorboxInstantService(prefs, api: realClient);
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final endpoint = request.uri.pathSegments.last;
          expect(request.headers['Authorization'], 'Bearer $key');
          Object? data;
          var status = 200;
          switch (endpoint) {
            case 'me':
              data = {'plan': 1};
            case 'createtorrent':
              status = 201;
              expect(request.method, 'POST');
              expect(Map.fromEntries((request.data as FormData).fields), {
                'magnet': 'magnet:?xt=urn:btih:${_hash(1)}',
                'add_only_if_cached': 'true',
                'allow_zip': 'false',
              });
              data = {'queued_id': '7'};
            case 'mylist':
              expect(request.uri.queryParameters, {
                'id': '7',
                'bypass_cache': 'true',
              });
              lists++;
              final torrent = {
                'id': 7,
                'files': lists == 1
                    ? []
                    : [
                        {'id': 9, 'name': 'Episode.mkv', 'size': 40},
                      ],
              };
              data = lists == 2
                  ? [
                      null,
                      {
                        'id': 2,
                        'files': [
                          {'id': 5, 'name': 'Wrong.mkv'},
                        ],
                      },
                      torrent,
                    ]
                  : torrent;
            case 'requestdl':
              linkCalls++;
              expect(request.uri.queryParameters, {
                'token': key,
                'torrent_id': '7',
                'file_id': '9',
                'zip_link': 'false',
                'redirect': 'false',
                'append_name': 'false',
              });
              data = 'http://cdn.example/video/$key';
            default:
              fail('Unexpected operation: $endpoint');
          }
          handler.resolve(
            Response<dynamic>(
              requestOptions: request,
              statusCode: status,
              data: {if (status != 201) 'success': true, 'data': data},
            ),
          );
        },
      ),
    );
    expect(await realService.connect(key), isTrue);
    final result = await realService.resolveStream(_stream(1));
    expect(result.state, TorboxResolutionState.resolved);
    expect(result.url, 'http://cdn.example/video/$key');
    expect(lists, 2);
    expect(linkCalls, 1);
    expect((await realClient.getTorrent(key, 7)).single.id, 9);
    expect(AppLogger.instance.contents, isNot(contains(key)));
  });

  test('logs the stage and redacts secrets echoed in TorBox failures', () async {
    const key = 'private+fixture/token';
    final dio = Dio();
    addTearDown(dio.close);
    final realService = TorboxInstantService(
      prefs,
      api: TorboxApiClient(dio: dio),
    );
    var failureEndpoint = 'createtorrent';
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final endpoint = request.uri.pathSegments.last;
          final failed = endpoint == failureEndpoint;
          final data = switch (endpoint) {
            'me' => {'plan': 1},
            'createtorrent' => {'id': 7},
            'mylist' => {
              'files': [
                {'id': 9, 'name': 'Episode.mkv'},
              ],
            },
            _ => null,
          };
          handler.resolve(
            Response<dynamic>(
              requestOptions: request,
              statusCode: failed
                  ? (endpoint == 'createtorrent' ? 404 : 503)
                  : 200,
              data: {
                'success': !failed,
                'data': data,
                if (failed)
                  'error': endpoint == 'createtorrent'
                      ? 'torrent_not_cached_yet'
                      : 'upstream_unavailable',
                if (failed)
                  'detail':
                      'Rejected token Bearer $key or encoded ${Uri.encodeComponent(key)}',
              },
            ),
          );
        },
      ),
    );
    expect(await realService.connect(key), isTrue);
    expect(
      (await realService.resolveStream(_stream(1))).state,
      TorboxResolutionState.notCached,
    );
    failureEndpoint = 'requestdl';
    expect(
      (await realService.resolveStream(_stream(1))).state,
      TorboxResolutionState.networkError,
    );
    final log = AppLogger.instance.contents;
    expect(
      log,
      contains('createtorrent HTTP 404 error=torrent_not_cached_yet'),
    );
    expect(log, contains('createTorrent: TorboxFailure.notCached'));
    expect(log, contains('requestdl HTTP 503 error=upstream_unavailable'));
    expect(log, contains('requestdl: TorboxFailure.networkError'));
    expect(log, contains('[redacted]'));
    expect(log, isNot(contains(key)));
    expect(log, isNot(contains(Uri.encodeComponent(key))));
  });

  test('persists permissive defaults and combines quality, range and codec filters', () async {
    final choices = [
      _choice('low', '720p x265 DV', '1 GB'),
      _choice('hdr', '4K HEVC HDR10+', '2 GB'),
      _choice('both', '1080p H.265', 'Dolby Vision HDR 700 MB'),
      _choice('avc', '2160p H.264 HDR', '950 MB'),
      _choice('av1', '2160p AV1 DoVi HDR10', '1.5GB'),
      _choice('sdr', '1080p HEVC', '3 GB'),
      _choice('unknown', 'Untitled', ''),
    ];
    List<String> ranked() => rankTorboxStreams(
      choices,
      TorboxPrefs(box).streamFilters,
      isCached: (_) => false,
    ).map((choice) => choice.label).toList();

    expect(ranked(), choices.map((choice) => choice.label));
    await prefs.setMinQuality('1080p');
    await prefs.setHdrFilter('only');
    await prefs.setDolbyVisionFilter('exclude');
    await prefs.setCodecFilter('hevc');
    expect(ranked(), ['hdr']);
    await prefs.setDolbyVisionFilter('only');
    expect(ranked(), ['both']);
    await prefs.setCodecFilter('av1');
    expect(ranked(), ['av1']);
    await prefs.setDolbyVisionFilter('any');
    await prefs.setCodecFilter('avc');
    expect(ranked(), ['avc']);
  });

  test(
    'ranks cache first, then preferences, then quality or size before capping',
    () async {
      final choices = [
        _choice('unknown', 'Untitled', ''),
        _choice('cached', '480p x264', '3,5 GB'),
        _choice('dual', '1080p DoVi HDR', '1.2 GB'),
        _choice('dv', '2160p DV', '', videoSize: 500000000),
        _choice('plain', '720p', '950 MB'),
        _choice('hdr', '4k HDR10+', '2 GB'),
        _choice('large', '2160p', '4 GB'),
      ];
      List<String> ranked() => rankTorboxStreams(
        choices,
        prefs.streamFilters,
        isCached: (choice) => choice.label == 'cached',
      ).map((choice) => choice.label).toList();

      await prefs.setDolbyVisionFilter('prefer');
      await prefs.setHdrFilter('prefer');
      await prefs.setStreamSortMode('quality');
      await prefs.setMaxResults(5);
      expect(ranked(), ['cached', 'dual', 'dv', 'hdr', 'large']);
      await prefs.setStreamSortMode('size_desc');
      expect(ranked(), ['cached', 'dual', 'hdr', 'dv', 'large']);
      await prefs.setStreamSortMode('size_asc');
      expect(ranked(), ['cached', 'dual', 'dv', 'hdr', 'plain']);
      await prefs.setMaxResults(0);
      expect(ranked().last, 'unknown');
    },
  );

  test('validates before writing the key to secure storage and clears it on disconnect', () async {
    expect(prefs.prepareLinksLimit, 1);
    expect(prefs.excludeUncachedP2p, isFalse);
    expect(prefs.enabled, isFalse);
    expect(await service.connect('invalid'), isFalse);
    expect(prefs.apiKey, isNull);
    expect(await service.connect(' testing-key '), isTrue);
    expect(service.isReady, isTrue);
    expect(box.values, isNot(contains('testing-key')));
    final reloaded = TorboxPrefs(box);
    await reloaded.load();
    expect(reloaded.apiKey, 'testing-key');
    await service.resolveStream(_stream(1));
    await service.disconnect();
    expect(service.isReady, isFalse);
    expect(service.account, isNull);
    await reloaded.load();
    expect(reloaded.apiKey, isNull);
    await service.connect('new-key');
    expect((await service.resolveStream(_stream(1))).url, endsWith('/2'));
  });

  test(
    'POST cache checks normalize, chunk, and match keys and alternate hashes',
    () async {
      final dio = Dio();
      final lengths = <int>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.method, 'POST');
            expect(options.path, endsWith('/torrents/checkcached'));
            expect(options.queryParameters, {'format': 'object'});
            expect(options.headers['Authorization'], 'Bearer testing-key');
            final hashes = (options.data as Map)['hashes'] as List<String>;
            lengths.add(hashes.length);
            expect(
              hashes.every((hash) => RegExp(r'^[a-f0-9]{40}$').hasMatch(hash)),
              isTrue,
            );
            handler.resolve(
              Response<dynamic>(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'success': true,
                  'data': {
                    hashes.first: {'name': 'Matched key'},
                    _hash(500): {'hash': hashes[1].toUpperCase()},
                    _hash(501): {
                      'alternative_hashes': [hashes.last],
                    },
                  },
                },
              ),
            );
          },
        ),
      );
      final client = TorboxApiClient(dio: dio);
      final hashes = List.generate(163, _hash);
      final cached = await client.checkCached('testing-key', [
        ...hashes.map((hash) => hash.toUpperCase()),
        hashes.first,
        'invalid',
      ]);
      expect(lengths, [80, 80, 3]);
      expect(cached, {
        for (final i in [0, 1, 79, 80, 81, 159, 160, 161, 162]) hashes[i],
      });
    },
  );

  test(
    'coalesces concurrent resolutions and refreshes or expires links',
    () async {
      await service.connect('testing-key');
      api.releaseCreate = Completer<void>();
      final first = service.resolveStream(_stream(1));
      final second = service.resolveStream(_stream(1));
      expect(api.creates, 1);
      api.releaseCreate!.complete();
      expect(await first, await second);
      final cached = await service.resolveStream(_stream(1));
      expect(cached.url, endsWith('/1'));
      expect(api.links, 1);
      final refreshed = await service.resolveStream(
        _stream(1),
        forceRefresh: true,
      );
      expect(refreshed.url, endsWith('/2'));
      now = now.add(TorboxInstantService.linkTtl);
      expect((await service.resolveStream(_stream(1))).url, endsWith('/3'));
    },
  );

  test(
    'guard hides uncached and unknown torrents and cache entries expire',
    () async {
      await service.connect('testing-key');
      final checked = await service.checkAvailability([_hash(1), _hash(2)]);
      expect(checked, {
        _hash(1): TorboxAvailability.cached,
        _hash(2): TorboxAvailability.uncached,
      });
      expect(await service.checkAvailability([_hash(1), _hash(2)]), checked);
      expect(api.checks, 1);
      expect(
        service.allowsTorrent(
          allowP2p: true,
          availability: TorboxAvailability.uncached,
        ),
        isTrue,
      );
      await prefs.setExcludeUncachedP2p(true);
      expect(
        service.allowsTorrent(
          allowP2p: true,
          availability: TorboxAvailability.uncached,
        ),
        isFalse,
      );
      expect(
        service.allowsTorrent(
          allowP2p: true,
          availability: TorboxAvailability.unknown,
        ),
        isFalse,
      );
      expect(
        service.allowsTorrent(
          allowP2p: false,
          availability: TorboxAvailability.cached,
        ),
        isTrue,
      );
      now = now.add(TorboxInstantService.availabilityTtl);
      api.failure = TorboxFailure.networkError;
      expect(
        (await service.checkAvailability([_hash(1)]))[_hash(1)],
        TorboxAvailability.unknown,
      );
      expect(api.checks, 2);
      expect(service.blocksP2p, isTrue);
    },
  );

  test('returns typed auth, network, and stale availability errors', () async {
    expect(
      (await service.resolveStream(_stream(1))).state,
      TorboxResolutionState.authError,
    );
    await service.connect('testing-key');
    for (final (failure, state) in [
      (TorboxFailure.authError, TorboxResolutionState.authError),
      (TorboxFailure.networkError, TorboxResolutionState.networkError),
      (TorboxFailure.notCached, TorboxResolutionState.notCached),
    ]) {
      api.failure = failure;
      expect((await service.resolveStream(_stream(1))).state, state);
      expect(
        (await service.checkAvailability([_hash(3)]))[_hash(3)],
        TorboxAvailability.unknown,
      );
    }
    expect(service.availabilityFor(_hash(1)), TorboxAvailability.uncached);
  });

  test(
    'sheet cancellation stops background work and preserves a joined play',
    () async {
      await service.connect('testing-key');
      await service.checkAvailability([_hash(1), _hash(2), _hash(3)]);
      api.releaseCreate = Completer<void>();
      final cancelled = TorboxPreparation();
      final background = service.prepareTopCached([
        _stream(2),
        _stream(1),
        _stream(3),
      ], cancelled);
      expect(api.creates, 1);
      cancelled.cancel();
      api.releaseCreate!.complete();
      await background;
      expect(api.lists, 0);

      api.releaseCreate = Completer<void>();
      final shared = TorboxPreparation();
      final prepared = service.prepareTopCached([_stream(1)], shared);
      final playback = service.resolveStream(_stream(1));
      shared.cancel();
      api.releaseCreate!.complete();
      await prepared;
      expect((await playback).state, TorboxResolutionState.resolved);
      expect(api.creates, 2);
    },
  );
}
