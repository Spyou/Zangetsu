import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_provider.dart';
import 'package:watch_app/core/aniyomi/aniyomi_source_info.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/video_source.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());

  @override
  bool hasEnabledScrapers = false;

  @override
  int revision = 0;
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

  String? request;

  @override
  Future<List<VideoSource>> getVideoSources(
    String episodeUrl, {
    bool fast = false,
  }) async {
    request = episodeUrl;
    return const [VideoSource(url: 'https://example.test/stream')];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late SourceRepository repo;

  const oldSource = (id: 'ani:7', name: 'Existing source');
  const nuvio = (id: 'nuvio', name: 'Nuvio Plugins');

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_routing_');
    Hive.init(dir.path);
    await PlaybackPrefs.init();
  });

  tearDownAll(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  setUp(() {
    final ani = AniyomiManager()
      ..register(
        AniyomiProvider(
          info: const AniyomiSourceInfo(
            id: 7,
            name: 'Existing source',
            lang: 'en',
            baseUrl: 'https://example.test',
            pkg: 'test.source',
            nsfw: false,
          ),
        ),
      );
    repo = SourceRepository(
      manager: ProviderManager(dio: Dio()),
      csManager: CloudStreamManager(),
      aniManager: ani,
      activeSource: ActiveSourceCubit(),
      prefs: PlaybackPrefs(),
    );
  });

  tearDown(() => sl.reset());

  test(
    'without registration, pickable and loaded sources keep their original rows',
    () {
      expect(repo.pickableSources, [oldSource]);
      expect(repo.loadedSources, [oldSource]);
      expect(repo.hasSource(oldSource.id), isTrue);
      expect(repo.displayName(oldSource.id), oldSource.name);
      expect(repo.hasSource(nuvio.id), isFalse);
    },
  );

  test(
    'routes the enabled source only through the pickable list and provider',
    () async {
      final manager = _Manager();
      final provider = _Provider(manager);
      sl.registerSingleton<NuvioManager>(manager);
      sl.registerSingleton<NuvioProvider>(provider);
      expect(repo.pickableSources, [oldSource]);
      expect(repo.hasSource(nuvio.id), isFalse);
      expect(await repo.ensureSourceLoaded(nuvio.id), isFalse);
      manager.hasEnabledScrapers = true;
      manager.revision++;
      expect(repo.pickableSources, [oldSource, nuvio]);
      expect(repo.loadedSources, [oldSource]);
      expect(repo.hasSource(nuvio.id), isTrue);
      expect(await repo.ensureSourceLoaded(nuvio.id), isTrue);
      expect(repo.displayName(nuvio.id), nuvio.name);
      final url = NuvioProvider.movieRef('42');
      expect(
        (await repo.sources(url, sourceId: nuvio.id)).single.url,
        'https://example.test/stream',
      );
      expect(provider.request, url);
    },
  );

  test('an enabled revision change invalidates the pickable cache', () {
    final manager = _Manager()..hasEnabledScrapers = true;
    sl.registerSingleton<NuvioManager>(manager);
    sl.registerSingleton<NuvioProvider>(_Provider(manager));
    final before = repo.pickableSources;
    expect(before, [oldSource, nuvio]);
    expect(repo.pickableSources, same(before));
    manager.revision++;
    expect(repo.pickableSources, isNot(same(before)));
    manager.hasEnabledScrapers = false;
    manager.revision++;
    expect(repo.pickableSources, [oldSource]);
  });
}
