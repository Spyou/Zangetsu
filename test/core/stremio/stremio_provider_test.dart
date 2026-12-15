import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_app/core/debrid/torbox_api_client.dart';
import 'package:watch_app/core/debrid/torbox_instant_service.dart';
import 'package:watch_app/core/debrid/torbox_prefs.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/home_section.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_provider.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

const _manifest = {
  'id': 'org.test.addon',
  'version': '1.0.0',
  'name': 'Test Addon',
  'resources': ['catalog', 'meta', 'stream', 'subtitles'],
  'types': ['movie', 'series'],
  'idPrefixes': ['tt'],
  'catalogs': [
    {
      'type': 'movie',
      'id': 'top',
      'name': 'Top Movies',
      'extra': [
        {'name': 'search'},
        {'name': 'skip'},
      ],
    },
    {
      'type': 'series',
      'id': 'shows',
      'name': 'Shows',
      'extra': [
        {'name': 'search'},
        {'name': 'skip'},
      ],
    },
  ],
};

const _seriesMeta = {
  'meta': {
    'id': 'tt0944947',
    'type': 'series',
    'name': 'Game of Thrones',
    'poster': 'https://img.example/poster.jpg',
    'background': 'https://img.example/bg.jpg',
    'logo': 'https://img.example/detail-title.png',
    'description': 'Noble families fight.',
    'releaseInfo': '2011-2019',
    'genres': ['Drama', 'Fantasy'],
    'videos': [
      {'id': 'tt0944947:0:1', 'title': 'Special', 'season': 0, 'episode': 1},
      {
        'id': 'tt0944947:1:1',
        'title': 'Winter Is Coming',
        'season': 1,
        'episode': 1,
        'thumbnail': 'https://img.example/1.jpg',
      },
      {
        'id': 'tt0944947:1:2',
        'title': 'The Kingsroad',
        'season': 1,
        'episode': 2,
      },
    ],
  },
};

const _movieMeta = {
  'meta': {
    'id': 'tt0372784',
    'type': 'movie',
    'name': 'Batman Begins',
    'poster': 'https://img.example/bb.jpg',
  },
};

/// A live TV channel: no videos array by design (a channel IS the stream,
/// played via stream/tv/{id}), no defaultVideoId.
const _channelMeta = {
  'meta': {
    'id': 'tt9000001',
    'type': 'tv',
    'name': 'Example Live',
    'poster': 'https://img.example/live.jpg',
  },
};

/// A series the addon knows but hasn't released: no videos YET.
const _scheduledMeta = {
  'meta': {
    'id': 'tt9999999',
    'type': 'series',
    'name': 'Coming Eventually',
    'behaviorHints': {'hasScheduledVideos': true},
  },
};

Map<String, Object?> _tvManifest() => {
  ..._manifest,
  'id': 'org.test.tv',
  'types': ['tv'],
  'catalogs': [
    {
      'type': 'tv',
      'id': 'channels',
      'name': 'Channels',
      'extra': [
        {'name': 'search'},
        {'name': 'skip'},
      ],
    },
  ],
};

const _streams = {
  'streams': [
    {
      'name': '4K',
      'title': 'WEB-DL',
      'url': 'https://cdn.example/v.m3u8',
      'behaviorHints': {
        'proxyHeaders': {
          'request': {'Referer': 'https://ref/', 'User-Agent': 'UA'},
        },
      },
    },
    {'name': 'Dup', 'url': 'https://cdn.example/v.m3u8'},
    {
      'name': 'Torrent',
      'infoHash': '0123456789abcdef0123456789abcdef01234567',
      'fileIdx': 0,
    },
  ],
};

class _FakeSecrets implements StremioSecretStore {
  final Map<String, String> values = {};

  @override
  Future<void> delete(String key) async => values.remove(key);

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

class _Server {
  final requests = <Uri>[];
  final failMetadataHosts = <String>{};
  final failCatalogHosts = <String>{};
  final holdCatalogHosts = <String, Completer<void>>{};
  final holdMetadataHosts = <String, Completer<void>>{};

  Future<http.Response> handle(http.Request request) async {
    requests.add(request.url);
    final path = request.url.path;
    if (path.endsWith('/manifest.json')) {
      if (request.url.host == 'same-name.example') {
        return _json({
          ..._manifest,
          'catalogs': [
            {
              'type': 'movie',
              'id': 'popular',
              'name': 'Popular',
              'extra': [
                {'name': 'search'},
              ],
            },
            {
              'type': 'series',
              'id': 'popular',
              'name': 'Popular',
              'extra': [
                {'name': 'search'},
              ],
            },
          ],
        });
      }
      if (request.url.host == 'catalog.example') {
        return _json({
          ..._manifest,
          'resources': ['catalog'],
          'catalogs': [
            ...(_manifest['catalogs'] as List),
            {
              'type': 'movie',
              'id': 'filtered',
              'name': 'Requires genre',
              'extra': [
                {
                  'name': 'genre',
                  'isRequired': true,
                  'options': ['Action'],
                },
              ],
            },
          ],
        });
      }
      if (request.url.host == 'tv.example') return _json(_tvManifest());
      return _json(
        request.url.host == 'unique.example'
            ? {..._manifest, 'id': 'org.unique.catalogue'}
            : _manifest,
      );
    }
    if (path.contains('/meta/')) {
      await holdMetadataHosts[request.url.host]?.future;
    }
    if (path.contains('/meta/') &&
        (request.url.host == 'catalog.example' ||
            failMetadataHosts.contains(request.url.host))) {
      return http.Response('', 404);
    }
    if (path.contains('/catalog/')) {
      await holdCatalogHosts[request.url.host]?.future;
      if (failCatalogHosts.contains(request.url.host)) {
        return http.Response('', 503);
      }
      return _json({
        'metas': [
          {
            'id': 'tt0372784',
            'type': 'movie',
            'name': 'Batman Begins',
            'poster': 'https://img.example/bb.jpg',
            'logo': 'https://img.example/catalogue-title.png',
            'posterShape': 'landscape',
            'landscapePoster': 'https://img.example/landscape.jpg',
          },
          {
            'id': 'tt0944947',
            'type': 'series',
            'name': 'Game of Thrones',
            'poster': 'https://img.example/poster.jpg',
            'background': 'https://img.example/bg.jpg',
          },
        ],
      });
    }
    if (path.contains('tt9999999')) return _json(_scheduledMeta);
    if (path.contains('/meta/series/')) return _json(_seriesMeta);
    if (path.contains('/meta/movie/')) return _json(_movieMeta);
    if (path.contains('/meta/tv/')) return _json(_channelMeta);
    if (path.contains('/stream/')) return _json(_streams);
    return _json({'metas': []});
  }

  http.Response _json(Object body) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), 200);
}

class _BrokenMetadataManager extends StremioManager {
  _BrokenMetadataManager({required super.client, required super.secrets});
  String? brokenId;

  @override
  Future<StremioMeta?> meta(
    String id, {
    required String type,
    required String itemId,
  }) async {
    if (id == brokenId) throw StateError('invalid metadata');
    return super.meta(id, type: type, itemId: itemId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late _FakeSecrets secrets;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('stremio_provider_test');
    Hive.init(tempDir.path);
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  setUp(() async {
    if (Hive.isBoxOpen(StremioManager.boxName)) {
      await Hive.box<Map>(StremioManager.boxName).close();
    }
    await Hive.deleteBoxFromDisk(StremioManager.boxName);
    secrets = _FakeSecrets();
  });

  StremioManager makeManager(_Server server) => StremioManager(
    client: StremioClient(httpClient: MockClient(server.handle)),
    secrets: secrets,
    clock: () => DateTime(2026, 1, 1),
  );

  Future<(StremioManager, StremioProvider, StremioInstallation)> setup({
    _Server? server,
  }) async {
    final s = server ?? _Server();
    final manager = makeManager(s);
    final installation = await manager.install('https://addon.example/addon');
    return (manager, StremioProvider(manager), installation);
  }

  test(
    'ready rows are published before a slow catalogue in stable order',
    () async {
      final gate = Completer<void>();
      final server = _Server()..holdCatalogHosts['slow.example'] = gate;
      final manager = makeManager(server);
      await manager.install('https://slow.example');
      final ready = await manager.install('https://ready.example');
      final snapshots = <List<HomeSection>>[];
      var completed = false;
      final loading = StremioProvider(manager)
          .getHome(onSections: snapshots.add)
          .then((rows) {
            completed = true;
            return rows;
          });
      try {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(completed, isFalse);
        expect(snapshots, isNotEmpty);
        expect(
          jsonDecode(snapshots.first.single.more!.categoryId!)['i'],
          ready.id,
        );
        expect(() => snapshots.first.clear(), throwsUnsupportedError);
      } finally {
        gate.complete();
      }
      final rows = (await loading)!;
      expect(rows.map((row) => row.title), [
        'Top Movies',
        'Shows',
        'Top Movies',
        'Shows',
      ]);
      expect(snapshots.first, hasLength(1));
      expect(
        snapshots.last.map((row) => row.more!.categoryId),
        rows.map((row) => row.more!.categoryId),
      );
    },
  );

  test('one slow catalogue does not hold back later ready jobs', () async {
    final gate = Completer<void>();
    final server = _Server()..holdCatalogHosts['slow.example'] = gate;
    final manager = makeManager(server);
    for (final host in ['slow', 'second', 'third']) {
      await manager.install('https://$host.example');
    }
    final loading = StremioProvider(manager).getHome();
    try {
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(
        server.requests.any(
          (u) => u.host == 'third.example' && u.path.contains('/catalog/'),
        ),
        isTrue,
      );
    } finally {
      gate.complete();
      await loading;
    }
  });

  test(
    'an unused metadata fallback failure cannot escape the request',
    () async {
      final server = _Server();
      final manager = _BrokenMetadataManager(
        client: StremioClient(httpClient: MockClient(server.handle)),
        secrets: secrets,
      );
      final origin = await manager.install('https://origin.example');
      manager.brokenId = (await manager.install('https://broken.example')).id;
      final detail = await StremioProvider(manager).getDetail(
        StremioRef(
          installationId: origin.id,
          type: 'series',
          itemId: 'tt0944947',
        ).encode(),
      );
      await Future<void>.delayed(Duration.zero);
      expect(detail.title, 'Game of Thrones');
    },
  );

  test('an unexpected preferred metadata error still propagates', () async {
    final server = _Server();
    final manager = _BrokenMetadataManager(
      client: StremioClient(httpClient: MockClient(server.handle)),
      secrets: secrets,
    );
    final origin = await manager.install('https://origin.example');
    await manager.install('https://fallback.example');
    manager.brokenId = origin.id;
    await expectLater(
      StremioProvider(manager).getDetail(
        StremioRef(
          installationId: origin.id,
          type: 'series',
          itemId: 'tt0944947',
        ).encode(),
      ),
      throwsStateError,
    );
  });

  test(
    'Home reports failed catalogue handles separately from ready rows',
    () async {
      final server = _Server()..failCatalogHosts.add('broken.example');
      final manager = makeManager(server);
      final broken = await manager.install('https://broken.example');
      final good = await manager.install('https://good.example');
      final failed = <String>[];
      final rows = (await StremioProvider(
        manager,
      ).getHome(onFailure: failed.add))!;
      expect(failed, hasLength(2));
      expect(failed.map((id) => jsonDecode(id)['i']), everyElement(broken.id));
      expect(
        rows.map((row) => jsonDecode(row.more!.categoryId!)['i']),
        everyElement(good.id),
      );
    },
  );

  test(
    'metadata fallbacks start early but origin priority still wins',
    () async {
      final gate = Completer<void>();
      final server = _Server()..holdMetadataHosts['origin.example'] = gate;
      final manager = makeManager(server);
      final origin = await manager.install('https://origin.example');
      await manager.install('https://fallback.example');
      var completed = false;
      final loading = StremioProvider(manager)
          .getDetail(
            StremioRef(
              installationId: origin.id,
              type: 'series',
              itemId: 'tt0944947',
            ).encode(),
          )
          .then((detail) {
            completed = true;
            return detail;
          });
      try {
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          server.requests.any(
            (u) => u.host == 'fallback.example' && u.path.contains('/meta/'),
          ),
          isTrue,
        );
        expect(completed, isFalse);
      } finally {
        gate.complete();
        expect((await loading).title, 'Game of Thrones');
      }
    },
  );

  test(
    'MPV episode resolution keeps torrent file selection for the correct episode',
    () async {
      final server = _Server();
      final (manager, provider, installed) = await setup(server: server);
      final episode = StremioRef(
        installationId: installed.id,
        type: 'series',
        itemId: 'tt0944947',
        videoId: 'tt0944947:1:2',
      );
      final sources = await provider.getVideoSources(
        episode.encode(),
        allowTorrent: true,
      );
      final torrent = sources.firstWhere(
        (source) => source.torrentFileIndex != null,
      );
      expect(torrent.torrentFileIndex, 0);
      expect(torrent.url, contains('so=0'));
      expect(
        server.requests.any((u) => u.path.contains('tt0944947%3A1%3A2')),
        isTrue,
      );
      expect(
        (await provider.getVideoSources(
          episode.encode(),
        )).every((source) => source.torrentFileIndex == null),
        isTrue,
      );
      expect(manager.enabled, isNotEmpty);
    },
  );

  test('TorBox resolves cached Stremio torrents to HTTPS and guards unknown results', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final prefs = TorboxPrefs(await Hive.openBox<dynamic>(TorboxPrefs.boxName));
    final dio = Dio();
    const hash = '0123456789abcdef0123456789abcdef01234567';
    var cacheAvailable = true;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final operation = options.uri.pathSegments.last;
          final failed = operation == 'checkcached' && !cacheAvailable;
          final data = switch (operation) {
            'me' => {'plan': 1},
            'checkcached' => {
              hash: {'name': 'Episode'},
            },
            'createtorrent' => {'torrent_id': 7},
            'mylist' => {
              'files': [
                {'id': 9, 'name': 'Show.S01E02.mkv', 'size': 100},
              ],
            },
            'requestdl' => 'https://torbox.example/episode.mkv',
            _ => throw StateError('Unexpected operation: $operation'),
          };
          handler.resolve(
            Response<dynamic>(
              requestOptions: options,
              statusCode: failed ? 503 : 200,
              data: {'success': !failed, 'data': data},
            ),
          );
        },
      ),
    );
    addTearDown(dio.close);
    var now = DateTime(2026);
    final torbox = TorboxInstantService(
      prefs,
      api: TorboxApiClient(dio: dio),
      now: () => now,
    );
    final (manager, _, installed) = await setup();
    final provider = StremioProvider(manager, torbox: () => torbox);
    final episode = StremioRef(
      installationId: installed.id,
      type: 'series',
      itemId: 'tt0944947',
      videoId: 'tt0944947:1:2',
    ).encode();

    expect(await torbox.connect('testing-key'), isTrue);
    // TV and ExoPlayer can use the resolved source even with P2P disabled.
    final cached = await provider.getVideoSources(episode);
    expect(cached.map((source) => source.url), [
      'https://torbox.example/episode.mkv',
      'https://cdn.example/v.m3u8',
    ]);
    expect(cached.first.torrentFileIndex, isNull);

    await provider.prefetchVideoSources(episode);
    await prefs.setMinQuality('2160p');
    final filtered = await provider.getVideoSources(episode, fast: true);
    expect(filtered.map((source) => source.url), ['https://cdn.example/v.m3u8']);
    await prefs.setMinQuality('any');

    cacheAvailable = false;
    now = now.add(TorboxInstantService.availabilityTtl);
    await provider.prefetchVideoSources(episode, allowTorrent: true);
    await prefs.setExcludeUncachedP2p(true);
    final guarded = await provider.getVideoSources(
      episode,
      fast: true,
      allowTorrent: true,
    );
    expect(guarded.map((source) => source.url), ['https://cdn.example/v.m3u8']);
  });

  test(
    'Home skips disabled addons and addons whose Home rows are all hidden',
    () async {
      final manager = makeManager(_Server());
      final first = await manager.install('https://first.example');
      final second = await manager.install('https://unique.example');
      final provider = StremioProvider(manager);
      await manager.setEnabled(first.id, false);
      var rows = await provider.getHome();
      expect(
        rows!.every(
          (row) => jsonDecode(row.more!.categoryId!)['i'] == second.id,
        ),
        isTrue,
      );
      await manager.setEnabled(first.id, true);
      await manager.setCatalogVisible(first.id, 'movie', 'top', false);
      await manager.setCatalogVisible(first.id, 'series', 'shows', false);
      rows = await provider.getHome();
      expect(rows, hasLength(2));
      expect(
        rows!.every(
          (row) => jsonDecode(row.more!.categoryId!)['i'] == second.id,
        ),
        isTrue,
      );
    },
  );

  test('Home includes every enabled catalogue addon in saved order', () async {
    final server = _Server();
    final manager = makeManager(server);
    final first = await manager.install('https://first.example');
    final second = await manager.install('https://second.example');
    final provider = StremioProvider(manager);
    final rows = await provider.getHome();
    expect(rows, hasLength(4));
    expect(rows!.map((row) => row.title), [
      'Top Movies',
      'Shows',
      'Top Movies',
      'Shows',
    ]);
    expect(rows.map((row) => jsonDecode(row.more!.categoryId!)['i']), [
      first.id,
      first.id,
      second.id,
      second.id,
    ]);
    expect(
      server.requests.where(
        (u) => u.host == 'second.example' && u.path.contains('/catalog/'),
      ),
      hasLength(2),
    );
    await manager.move(second.id, -1);
    final reordered = await provider.getHome();
    expect(reordered, hasLength(4));
    expect(reordered!.map((row) => jsonDecode(row.more!.categoryId!)['i']), [
      second.id,
      second.id,
      first.id,
      first.id,
    ]);
  });

  test(
    'Home includes catalogue addons with different manifest identities',
    () async {
      final manager = makeManager(_Server());
      await manager.install('https://first.example');
      await manager.install('https://unique.example');
      expect(await StremioProvider(manager).getHome(), hasLength(4));
    },
  );

  test('hiding one row leaves the other addons visible', () async {
    final manager = makeManager(_Server());
    final first = await manager.install('https://first.example');
    final second = await manager.install('https://second.example');
    await manager.setCatalogVisible(first.id, 'movie', 'top', false);
    final rows = await StremioProvider(manager).getHome();
    expect(rows, hasLength(3));
    expect(rows!.map((row) => jsonDecode(row.more!.categoryId!)['i']), [
      first.id,
      second.id,
      second.id,
    ]);
  });

  test('a failing catalogue addon does not hide the other addons', () async {
    final server = _Server()..failCatalogHosts.add('first.example');
    final manager = makeManager(server);
    await manager.install('https://first.example');
    final second = await manager.install('https://second.example');

    final rows = await StremioProvider(manager).getHome();

    expect(rows, hasLength(2));
    expect(rows!.map((row) => jsonDecode(row.more!.categoryId!)['i']), [
      second.id,
      second.id,
    ]);
  });

  test('disabled metadata addons are not used as fallback', () async {
    final server = _Server();
    final manager = makeManager(server);
    final catalog = await manager.install('https://catalog.example');
    final meta = await manager.install('https://metadata.example');
    await manager.setEnabled(meta.id, false);
    await expectLater(
      StremioProvider(manager).getDetail(
        StremioRef(
          installationId: catalog.id,
          type: 'movie',
          itemId: 'tt0372784',
        ).encode(),
      ),
      throwsA(isA<StremioInstallException>()),
    );
    expect(server.requests.where((u) => u.path.contains('/meta/')), isEmpty);
  });

  test('defines one Stremio source', () async {
    final (_, provider, _) = await setup();
    final info = await provider.getInfo();
    expect(provider.sourceId, 'stremio');
    expect(provider.displayName, 'Stremio');
    expect(info.name, 'Stremio');
    expect(info.type, ProviderType.movie);
  });

  test('home rows are named per catalogue and carry a browse handle', () async {
    final (_, provider, installation) = await setup();
    final sections = await provider.getHome();

    expect(sections, isNotNull);
    expect(sections!.map((s) => s.title), ['Top Movies', 'Shows']);
    final first = sections.first.items.first;
    expect(first.sourceId, 'stremio');
    expect(first.id, 'movie:tt0372784');
    expect(first.titleLogo, 'https://img.example/catalogue-title.png');
    expect(first.posterShape, 'landscape');
    expect(first.landscapePoster, 'https://img.example/landscape.jpg');
    expect(first.copyWith(savedFrom: 'stremio').posterShape, 'landscape');
    expect(first.toJson(), isNot(contains('posterShape')));
    expect(first.url, startsWith('stremio://ref?'));
    expect(StremioRef.parse(first.url).installationId, installation.id);
    expect(sections.first.more?.kind, 'stremio_catalog');
    expect(sections.first.more?.sourceId, 'stremio');
  });

  test('title logos reuse the same metadata request as detail', () async {
    final server = _Server();
    final (_, provider, installation) = await setup(server: server);
    final ref = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
    );
    final item = MediaItem(
      id: 'series:tt0944947',
      title: 'Example',
      url: ref.encode(),
      type: ProviderType.movie,
      sourceId: 'stremio',
    );
    final results = await Future.wait<Object?>([
      provider.getDetail(item.url),
      provider.titleLogoFor(item),
    ]);
    expect(results.last, 'https://img.example/detail-title.png');
    expect(
      server.requests.where((u) => u.path.contains('/meta/')),
      hasLength(1),
    );
  });

  test(
    'grouped search keeps results per enabled addon and isolates failures',
    () async {
      final server = _Server();
      final manager = makeManager(server);
      final first = await manager.install('https://first.example');
      final second = await manager.install('https://unique.example');
      final disabled = await manager.install('https://disabled.example');
      final broken = await manager.install('https://broken.example');
      await manager.setEnabled(disabled.id, false);
      server.failCatalogHosts.add('broken.example');
      server.requests.clear();

      final groups = await StremioProvider(
        manager,
      ).searchAddons('batman').toList();
      final firstRows = groups.where((group) => group.id == first.id).toList();
      final secondRows = groups
          .where((group) => group.id == second.id)
          .toList();
      final brokenRows = groups
          .where((group) => group.id == broken.id)
          .toList();
      expect(
        firstRows.map((row) => row.category),
        unorderedEquals(['Top Movies', 'Shows']),
      );
      expect(secondRows, hasLength(2));
      expect(brokenRows, hasLength(2));
      expect(brokenRows.every((row) => row.items.isEmpty), isTrue);
      expect(firstRows.first.items, hasLength(2));
      expect(firstRows.first.items.first.sourceId, 'stremio');
      expect(
        StremioRef.parse(firstRows.first.items.first.url).installationId,
        first.id,
      );
      expect(
        StremioRef.parse(secondRows.first.items.first.url).installationId,
        second.id,
      );
      expect(
        server.requests.where((uri) => uri.host == 'disabled.example'),
        isEmpty,
      );
    },
  );

  test('same-named movie and series catalogues have distinct labels', () async {
    final manager = makeManager(_Server());
    await manager.install('https://same-name.example');
    final rows = await StremioProvider(
      manager,
    ).searchAddons('example').toList();
    expect(
      rows.map((row) => row.category),
      unorderedEquals(['Popular · Movies', 'Popular · Series']),
    );
  });

  test('a slow addon does not delay another addon search result', () async {
    final server = _Server();
    final gate = Completer<void>();
    final manager = StremioManager(
      client: StremioClient(
        httpClient: MockClient((request) async {
          if (request.url.host == 'slow.example' &&
              request.url.path.contains('/catalog/')) {
            await gate.future;
          }
          return server.handle(request);
        }),
      ),
      secrets: secrets,
      clock: () => DateTime(2026, 1, 1),
    );
    await manager.install('https://slow.example');
    final fast = await manager.install('https://unique.example');
    try {
      final first = await StremioProvider(
        manager,
      ).searchAddons('batman').first.timeout(const Duration(seconds: 2));
      expect(first.id, fast.id);
      expect(first.items, isNotEmpty);
    } finally {
      gate.complete();
    }
  });

  test(
    'browsing sends the advertised genre and rejects disabled addons',
    () async {
      final server = _Server();
      final manager = makeManager(server);
      final addon = await manager.install('https://catalog.example');
      final provider = StremioProvider(manager);
      server.requests.clear();
      final items = await provider.browseCatalog(
        installationId: addon.id,
        type: 'movie',
        catalogId: 'filtered',
        page: 1,
        genre: 'Action',
      );
      expect(items, isNotEmpty);
      expect(server.requests.single.path, contains('genre=Action'));
      server.requests.clear();
      await provider.browseCatalog(
        installationId: addon.id,
        type: 'movie',
        catalogId: 'top',
        page: 2,
      );
      expect(server.requests.single.path, contains('skip=100'));
      await expectLater(
        provider.browseCatalog(
          installationId: addon.id,
          type: 'movie',
          catalogId: 'filtered',
          page: 1,
          genre: 'Unknown',
        ),
        throwsA(isA<StremioInstallException>()),
      );
      await manager.setEnabled(addon.id, false);
      await expectLater(
        provider.browseCatalog(
          installationId: addon.id,
          type: 'movie',
          catalogId: 'filtered',
          page: 1,
          genre: 'Action',
        ),
        throwsA(isA<StremioInstallException>()),
      );
    },
  );

  test('browse only offers catalogues whose required extras are supported', () {
    expect(
      StremioProvider.supportsBrowseCatalog(
        const StremioCatalog(
          type: 'movie',
          id: 'required-search',
          name: 'Search',
          extras: [StremioExtra(name: 'search', isRequired: true)],
        ),
      ),
      isFalse,
    );
    expect(
      StremioProvider.supportsBrowseCatalog(
        const StremioCatalog(
          type: 'movie',
          id: 'genre',
          name: 'Genre',
          extras: [
            StremioExtra(name: 'genre', isRequired: true, options: ['Action']),
          ],
        ),
      ),
      isTrue,
    );
  });

  test('search dedupes across installations and pages with skip', () async {
    final server = _Server();
    final (manager, provider, _) = await setup(server: server);
    await manager.install('https://b.example/addon');

    final page1 = await provider.search('batman', 1);
    expect(page1.map((i) => i.id).toSet(), {
      'movie:tt0372784',
      'series:tt0944947',
    });
    expect(page1, hasLength(2));

    server.requests.clear();
    await provider.search('batman', 2);
    expect(
      server.requests.where((u) => u.path.contains('/catalog/')),
      isNotEmpty,
    );
    for (final uri in server.requests.where(
      (u) => u.path.contains('/catalog/'),
    )) {
      expect(uri.path, contains('skip=100'));
      expect(uri.path, contains('search=batman'));
    }
  });

  test(
    'catalogue-only titles use a compatible metadata addon for details and episodes',
    () async {
      final server = _Server();
      final manager = makeManager(server);
      final catalog = await manager.install('https://catalog.example');
      await manager.install('https://metadata.example');
      final provider = StremioProvider(manager);
      final ref = StremioRef(
        installationId: catalog.id,
        type: 'series',
        itemId: 'tt0944947',
      );
      final detail = await provider.getDetail(ref.encode());
      expect(detail.title, 'Game of Thrones');
      expect(detail.episodes, isNotEmpty);
      expect(await provider.getEpisodes(ref.encode()), detail.episodes);
      expect(
        server.requests.where(
          (u) => u.host == 'catalog.example' && u.path.contains('/meta/'),
        ),
        isEmpty,
      );
    },
  );

  test('metadata failure tries the next compatible enabled addon', () async {
    final server = _Server()..failMetadataHosts.add('broken.example');
    final manager = makeManager(server);
    final first = await manager.install('https://broken.example');
    await manager.install('https://working.example');
    final detail = await StremioProvider(manager).getDetail(
      StremioRef(
        installationId: first.id,
        type: 'movie',
        itemId: 'tt0372784',
      ).encode(),
    );
    expect(detail.title, 'Batman Begins');
  });

  test('addon-local IDs never cross into another metadata addon', () async {
    final server = _Server();
    final manager = makeManager(server);
    final catalog = await manager.install('https://catalog.example');
    await manager.install('https://metadata.example');
    await expectLater(
      StremioProvider(manager).getDetail(
        StremioRef(
          installationId: catalog.id,
          type: 'movie',
          itemId: 'local:7',
        ).encode(),
      ),
      throwsA(isA<StremioInstallException>()),
    );
    expect(server.requests.where((u) => u.path.contains('/meta/')), isEmpty);
  });

  test(
    'Home excludes catalogues requiring a year or genre selection',
    () async {
      final manager = makeManager(_Server());
      await manager.install('https://catalog.example');
      final rows = await StremioProvider(manager).getHome();
      expect(rows, hasLength(2));
      expect(rows!.map((r) => r.title), isNot(contains('Requires genre')));
    },
  );

  test(
    'default Home reads the live manifest instead of fixed fallback rows',
    () async {
      final server = _Server();
      final manager = makeManager(server);
      await manager.ensureDefaultMetadata();
      expect(manager.installations.single.catalogs, hasLength(6));
      final rows = await StremioProvider(manager).getHome();
      expect(rows!.map((row) => row.title), ['Top Movies', 'Shows']);
      expect(
        server.requests.any((u) => u.path.endsWith('/manifest.json')),
        isTrue,
      );
    },
  );

  test('Home skips hidden rows while metadata keeps working', () async {
    final (manager, provider, installation) = await setup();
    await manager.setCatalogVisible(installation.id, 'movie', 'top', false);
    final rows = await provider.getHome();
    expect(rows!.map((row) => row.title), ['Shows']);
    expect(
      (await provider.getDetail(
        StremioRef(
          installationId: installation.id,
          type: 'movie',
          itemId: 'tt0372784',
        ).encode(),
      )).title,
      'Batman Begins',
    );
  });

  test('detail uses addon metadata and the full episode ids', () async {
    final (_, provider, installation) = await setup();
    final ref = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
    );
    final detail = await provider.getDetail(ref.encode());

    expect(detail.id, 'series:tt0944947');
    expect(detail.title, 'Game of Thrones');
    expect(detail.cover, 'https://img.example/poster.jpg');
    expect(detail.banner, 'https://img.example/bg.jpg');
    expect(detail.year, '2011');
    expect(detail.genres, ['Drama', 'Fantasy']);
    expect(detail.imdbId, 'tt0944947');
    expect(detail.tmdbIsTv, isTrue);
    expect(detail.sourceId, 'stremio');

    expect(detail.episodes, hasLength(3));
    expect(detail.episodes.first.season, 0);
    expect(detail.episodes.first.number, 1);
    final episode = detail.episodes[2];
    expect(episode.title, 'The Kingsroad');
    expect(episode.number, 2);
    expect(episode.id, 'tt0944947:1:2');
    expect(StremioRef.parse(episode.url).videoId, 'tt0944947:1:2');
  });

  test('a movie without videos gets one metadata-id entry', () async {
    final (_, provider, installation) = await setup();
    final ref = StremioRef(
      installationId: installation.id,
      type: 'movie',
      itemId: 'tt0372784',
    );
    final detail = await provider.getDetail(ref.encode());

    expect(detail.episodes, hasLength(1));
    expect(detail.id, 'movie:tt0372784');
    expect(detail.episodes.single.url, ref.encode());
    expect(StremioRef.parse(detail.episodes.single.url).videoId, isNull);
  });

  test('a scheduled series reports not-yet-aired with no episodes', () async {
    final server = _Server();
    final manager = makeManager(server);
    final installation = await manager.install('https://addon.example/addon');
    final provider = StremioProvider(manager);
    final detail = await provider.getDetail(
      StremioRef(
        installationId: installation.id,
        type: 'series',
        itemId: 'tt9999999',
      ).encode(),
    );
    expect(detail.hasScheduledVideos, isTrue);
    expect(detail.episodes, isEmpty);
  });

  test('a live channel without videos gets one playable Live entry', () async {
    final server = _Server();
    final manager = makeManager(server);
    final installation = await manager.install('https://tv.example/addon');
    final provider = StremioProvider(manager);
    final ref = StremioRef(
      installationId: installation.id,
      type: 'tv',
      itemId: 'tt9000001',
    );
    final detail = await provider.getDetail(ref.encode());

    expect(detail.episodes, hasLength(1));
    final live = detail.episodes.single;
    // No video id: streams resolve via stream/tv/{itemId}.
    expect(StremioRef.parse(live.url).videoId, isNull);
    final sources = await provider.getVideoSources(live.url);
    expect(sources, isNotEmpty);
    expect(
      server.requests.any((u) => u.path.contains('/stream/')),
      isTrue,
    );
  });

  test('removed origin installation falls back for a verified id', () async {
    final (manager, provider, installation) = await setup();
    final ref = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
    );
    await manager.remove(installation.id);
    await manager.install('https://b.example/addon');

    final detail = await provider.getDetail(ref.encode());
    expect(detail.id, 'series:tt0944947');
    expect(detail.title, 'Game of Thrones');
  });

  test('removed origin with no compatible addon fails visibly', () async {
    final (manager, provider, installation) = await setup();
    final ref = StremioRef(
      installationId: installation.id,
      type: 'movie',
      itemId: 'local:7',
    );
    await manager.remove(installation.id);

    await expectLater(
      provider.getDetail(ref.encode()),
      throwsA(isA<StremioInstallException>()),
    );
  });

  test('episodes resolve from the selected video id', () async {
    final server = _Server();
    final (_, provider, installation) = await setup(server: server);
    final ref = StremioRef(
      installationId: installation.id,
      type: 'series',
      itemId: 'tt0944947',
      videoId: 'tt0944947:1:2',
    );

    final episodes = await provider.getEpisodes(ref.encode());
    expect(episodes, hasLength(3));
    expect(episodes[2].id, 'tt0944947:1:2');
  });

  test(
    'prefetched MPV links are consumed only for the exact episode and torrent mode',
    () async {
      final server = _Server();
      final manager = StremioManager(
        client: StremioClient(httpClient: MockClient(server.handle)),
        secrets: secrets,
        streamsTtl: Duration.zero,
      );
      final installed = await manager.install('https://addon.example/addon');
      final provider = StremioProvider(manager);
      final ref = StremioRef(
        installationId: installed.id,
        type: 'series',
        itemId: 'tt0944947',
        videoId: 'tt0944947:1:2',
      );
      await provider.prefetchVideoSources(ref.encode(), allowTorrent: true);
      server.requests.clear();
      final warmed = await provider.getVideoSources(
        ref.encode(),
        fast: true,
        allowTorrent: true,
      );
      expect(warmed.any((s) => s.torrentFileIndex == 0), isTrue);
      expect(
        server.requests.where((u) => u.path.contains('/stream/')),
        isEmpty,
      );
      await provider.prefetchVideoSources(ref.encode(), allowTorrent: true);
      server.requests.clear();
      await provider.getVideoSources(
        ref.withVideo('tt0944947:1:3').encode(),
        fast: true,
        allowTorrent: true,
      );
      expect(
        server.requests.any((u) => u.path.contains('tt0944947%3A1%3A3')),
        isTrue,
      );
      server.requests.clear();
      final direct = await provider.getVideoSources(ref.encode(), fast: true);
      expect(direct.every((s) => s.torrentFileIndex == null), isTrue);
      expect(
        server.requests.where((u) => u.path.contains('/stream/')),
        isNotEmpty,
      );
    },
  );

  test('changing an addon invalidates the prefetched links', () async {
    final server = _Server();
    final (manager, provider, installed) = await setup(server: server);
    final ref = StremioRef(
      installationId: installed.id,
      type: 'movie',
      itemId: 'tt0372784',
    );
    await provider.prefetchVideoSources(ref.encode(), allowTorrent: true);
    await manager.setEnabled(installed.id, false);
    expect(
      await provider.getVideoSources(
        ref.encode(),
        fast: true,
        allowTorrent: true,
      ),
      isEmpty,
    );
  });

  test('sources keep exact headers, dedupe and skip torrents', () async {
    final server = _Server();
    final manager = makeManager(server);
    final first = await manager.install('https://a.example/addon');
    await manager.install('https://b.example/addon');
    final provider = StremioProvider(manager);

    final ref = StremioRef(
      installationId: first.id,
      type: 'movie',
      itemId: 'tt0372784',
    );
    final sources = await provider.getVideoSources(ref.encode());

    expect(sources, hasLength(1));
    expect(sources.single.url, 'https://cdn.example/v.m3u8');
    expect(sources.single.headers, {
      'Referer': 'https://ref/',
      'User-Agent': 'UA',
    });
    expect(sources.single.quality, '4k');
    expect(sources.single.label, '4K · WEB-DL');
    expect(sources.single.container, isNotNull);
  });
}
