import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_ref.dart';
import 'package:watch_app/features/detail/stremio_episode_links_sheet.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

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

  for (final useHints in [true, false]) {
    testWidgets('addon-local sheet with hints = $useHints', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                return TextButton(
                  onPressed: () => showStremioEpisodeLinksSheet(
                    context,
                    manager: manager,
                    ref: const StremioRef(
                      installationId: 'addon',
                      type: 'series',
                      itemId: 'local',
                      videoId: 'opaque',
                    ),
                    title: 'Title',
                    nuvioHints: useHints
                        ? const StremioNuvioHints(
                            tmdbId: 42,
                            isTv: true,
                            season: 2,
                            episode: 3,
                          )
                        : null,
                  ),
                  child: const Text('Open'),
                );
              },
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(
        provider.query,
        useHints
            ? const NuvioQuery(
                tmdbId: '42',
                mediaType: 'tv',
                season: 2,
                episode: 3,
              )
            : null,
      );
      expect(find.text('BETA'), useHints ? findsOneWidget : findsNothing);
    });
  }
}
