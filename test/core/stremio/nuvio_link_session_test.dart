import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/stremio/stremio_link_session.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/features/detail/stremio_episode_links_sheet.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

const ref = StremioRef(
  installationId: 'addon',
  type: 'series',
  itemId: 'tmdb:42',
  videoId: 'tmdb:42:2:3',
);
const video = VideoSource(
  url: 'https://video.test/clip.m3u8',
  label: 'Plugin test link',
  headers: {'Referer': 'https://video.test/'},
);

class _AddonManager extends StremioManager {
  static const addon = StremioInstallation(
    id: 'addon',
    name: 'Fixture addon',
    version: '1',
    manifestId: 'fixture',
    types: ['series'],
    idPrefixes: [],
    resources: [StremioResourceDescriptor(name: 'stream')],
    catalogs: [],
    enabled: true,
    revision: 1,
    createdAt: 0,
    urlDigest: '',
  );

  @override
  List<StremioInstallation> get enabled => [addon];

  @override
  StremioInstallation? byId(String id) => id == addon.id ? addon : null;

  @override
  Future<List<StremioStream>> streams(
    String id, {
    required String type,
    required String itemId,
  }) async => const [
    StremioStream(
      kind: StremioStreamKind.direct,
      url: 'https://addon.test/video.mp4',
    ),
  ];
}

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());
  @override
  bool hasEnabledScrapers = true;
  @override
  bool enableInStremioMode = true;
}

class _Provider extends NuvioProvider {
  _Provider(NuvioManager manager)
    : super(
        manager: manager,
        runtime: NuvioRuntime(
          fetch: (_) async => throw StateError('Unexpected fetch'),
        ),
        tvEpisodes: (_) async => [],
      );

  CancelToken? token;
  NuvioQuery? query;
  Future<List<VideoSource>> Function() answer = () async => [video];

  @override
  Future<List<VideoSource>> getLinkSheetSources(
    NuvioQuery value,
    CancelToken cancel,
  ) {
    token = cancel;
    query = value;
    return answer();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _AddonManager manager;
  late _Manager nuvio;
  late _Provider provider;

  setUp(() {
    manager = _AddonManager();
    nuvio = _Manager();
    provider = _Provider(nuvio);
    sl.registerSingleton<NuvioManager>(nuvio);
    sl.registerSingleton<NuvioProvider>(provider);
  });
  tearDown(() => sl.reset());

  Future<List<String>> groupIds(StremioLinkSession session) async {
    addTearDown(session.dispose);
    await session.done;
    return session.currentGroups.map((group) => group.installation.id).toList();
  }

  test(
    'default, disabled and missing coordinates preserve addon groups',
    () async {
      expect(await groupIds(manager.openLinks(ref)), ['addon']);
      expect(await groupIds(manager.openLinks(ref, includeNuvio: false)), [
        'addon',
      ]);
      expect(
        await groupIds(
          manager.openLinks(ref.withVideo(null), includeNuvio: true),
        ),
        ['addon'],
      );
      nuvio.hasEnabledScrapers = false;
      expect(await groupIds(manager.openLinks(ref, includeNuvio: true)), [
        'addon',
      ]);
      expect(provider.token, isNull);
      nuvio.hasEnabledScrapers = true;
      nuvio.enableInStremioMode = false;
      expect(await groupIds(manager.openLinks(ref, includeNuvio: true)), [
        'addon',
      ]);
      expect(provider.token, isNull);
    },
  );

  test('a failed plugin batch leaves the addon group ready', () async {
    provider.answer = () async => throw StateError('Fixture failure');
    final session = manager.openLinks(ref, includeNuvio: true);
    expect(await groupIds(session), ['addon', 'nuvio']);
    expect(session.currentGroups.map((group) => group.state), [
      StremioLinkGroupState.ready,
      StremioLinkGroupState.error,
    ]);
  });

  test('runtime distinguishes failed scrapes from empty results', () async {
    final runtime = NuvioRuntime(
      fetch: (_) async => throw StateError('Unexpected fetch'),
    );
    addTearDown(runtime.dispose);
    const query = NuvioQuery(tmdbId: '42', mediaType: 'movie');
    expect(
      await runtime.runForLinkSheet(
        code: 'module.exports.getStreams = () => [];',
        scraperUid: 'fixture',
        query: query,
      ),
      isEmpty,
    );
    expect(
      await runtime.runForLinkSheet(
        code: 'module.exports.getStreams = () => { throw Error("fixture"); };',
        scraperUid: 'fixture',
        query: query,
      ),
      isNull,
    );
  });

  test('disposal cancels an in-flight plugin batch', () async {
    provider.answer = () => Completer<List<VideoSource>>().future;
    final session = manager.openLinks(ref, includeNuvio: true);
    await Future<void>.delayed(Duration.zero);
    expect(
      provider.query,
      const NuvioQuery(tmdbId: '42', mediaType: 'tv', season: 2, episode: 3),
    );
    expect(session.currentGroups.first.state, StremioLinkGroupState.ready);
    session.dispose();
    await session.done;
    expect(provider.token?.isCancelled, isTrue);
  });

  testWidgets('visible sheet selects a badged plugin link with its headers', (
    tester,
  ) async {
    VideoSource? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              return TextButton(
                onPressed: () async {
                  picked = await showStremioEpisodeLinksSheet(
                    context,
                    manager: manager,
                    ref: ref,
                    title: 'Fixture title',
                  );
                },
                child: const Text('Open'),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('BETA'), findsOneWidget);
    final link = find.text('Plugin test link');
    expect(link, findsOneWidget);
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(picked?.url, video.url);
    expect(picked?.headers, video.headers);
  });
}
