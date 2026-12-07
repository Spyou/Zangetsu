import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/l10n/app_localizations.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/core/playback/pinned_sources.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/source_health_store.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_downloader.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/provider/provider_repo_registry.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/core/ui/source_switcher.dart';
import 'package:watch_app/core/zmode/source_order_prefs.dart';
import 'package:watch_app/core/zmode/source_score_store.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/zmode/zmode_module.dart';

class _FakeManager implements ProviderRuntimeLoader {
  @override
  JsProvider? get(String id) => null;
  @override
  Future<void> load({
    required String sourceId,
    required String jsSource,
    String originRepoUrl = '',
    String displayName = '',
  }) async {}
  @override
  void setSettings(String sourceId, Map<String, dynamic> settings) {}
  @override
  void remove(String id) {}
}

class _FakeFetcher implements ProviderJsFetcher {
  @override
  Future<CachedProvider> fetch({
    required String name,
    required String url,
    bool force = false,
  }) async =>
      CachedProvider(name: name, jsCode: '', url: url, fetchedAt: DateTime.now());
  @override
  Future<void> remove(String name) async {}
}

class _FakeProviderManager implements ProviderManager {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  List<JsProvider> get all => const [];

  @override
  JsProvider? get(String id) => null;
}

class _TestCsManager extends CloudStreamManager {
  _TestCsManager(this._sources);
  final List<CloudStreamProvider> _sources;

  @override
  List<CloudStreamProvider> get all => _sources;

  @override
  List<CloudStreamProvider> get enabled => _sources;

  @override
  CloudStreamProvider? get(String id) =>
      _sources.where((s) => s.sourceId == id).firstOrNull;
}

void main() {
  late Directory tempDir;
  late ActiveSourceCubit activeSource;
  late ContentModeCubit modeCubit;
  late NuvioManager nuvioManager;
  late SourceRepository sourceRepo;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await sl.reset();
    tempDir = await Directory.systemTemp.createTemp('source_picker_nuvio_');
    Hive.init(tempDir.path);
    await ProviderRegistry.init();
    await ProviderReposRegistry.init();
    await PlaybackPrefs.init();
    await PinnedSources.init();
    await CloudStreamManager.init();
    await SourceHealthStore.init();

    final scriptDir = Directory('${tempDir.path}/scripts')..createSync();
    nuvioManager = NuvioManager(
      scriptStore: NuvioScriptStore(directoryProvider: () async => scriptDir),
    );
    await nuvioManager.init();
    await Hive.box<Map>(NuvioManager.reposBoxName).putAll({
      'repo_secret': const NuvioRepo(
        id: 'repo_secret',
        name: 'Hidden Repo Name',
        manifestUrl: 'https://example.com/manifest.json',
        addedAtMs: 1,
        updatedAtMs: 1,
      ).toMap(),
      'repo_empty': const NuvioRepo(
        id: 'repo_empty',
        name: 'Empty Repo Name',
        manifestUrl: 'https://example.com/empty.json',
        addedAtMs: 1,
        updatedAtMs: 1,
      ).toMap(),
    });
    await Hive.box<Map>(NuvioManager.scrapersBoxName).putAll({
      'repo_secret:vid': const NuvioScraper(
        uid: 'repo_secret:vid',
        repoId: 'repo_secret',
        manifestId: 'vid',
        name: 'VidSrc',
        scriptUrl: 'https://example.com/vid.js',
        filename: 'vid.js',
        supportedTypes: ['movie', 'tv'],
        enabled: true,
        updatedAtMs: 1,
      ).toMap(),
      'repo_secret:emb': const NuvioScraper(
        uid: 'repo_secret:emb',
        repoId: 'repo_secret',
        manifestId: 'emb',
        name: 'AutoEmbed',
        scriptUrl: 'https://example.com/emb.js',
        filename: 'emb.js',
        supportedTypes: ['movie', 'tv'],
        enabled: true,
        updatedAtMs: 1,
      ).toMap(),
      'repo_secret:off': const NuvioScraper(
        uid: 'repo_secret:off',
        repoId: 'repo_secret',
        manifestId: 'off',
        name: 'DisabledPlugin',
        scriptUrl: 'https://example.com/off.js',
        filename: 'off.js',
        supportedTypes: ['movie'],
        enabled: false,
        updatedAtMs: 1,
      ).toMap(),
      'repo_empty:dead': const NuvioScraper(
        uid: 'repo_empty:dead',
        repoId: 'repo_empty',
        manifestId: 'dead',
        name: 'DisabledInEmptyRepo',
        scriptUrl: 'https://example.com/dead.js',
        filename: 'dead.js',
        supportedTypes: ['movie'],
        enabled: false,
        updatedAtMs: 1,
      ).toMap(),
    });
    await nuvioManager.init();

    final csManager = _TestCsManager([
      CloudStreamProvider(
        name: 'AniKoto',
        lang: 'en',
        types: const ['Anime'],
        sourcePlugin: 'AniKoto@1@csrepo',
      ),
    ]);

    sl.registerSingleton<ProviderRegistry>(
      ProviderRegistry(
        downloader: _FakeFetcher(),
        manager: _FakeManager(),
        repos: ProviderReposRegistry(dio: Dio()),
      ),
    );
    sl.registerSingleton<ProviderReposRegistry>(ProviderReposRegistry(dio: Dio()));
    sl.registerSingleton<PlaybackPrefs>(PlaybackPrefs());
    sl.registerSingleton<CloudStreamManager>(csManager);
    sl.registerSingleton<AniyomiManager>(AniyomiManager());
    sl.registerSingleton<NuvioManager>(nuvioManager);
    sl.registerSingleton<NuvioProvider>(
      NuvioProvider(
        manager: nuvioManager,
        runtime: NuvioRuntime(useBackgroundIsolate: false),
      ),
    );
    sl.registerSingleton<SourceHealthStore>(SourceHealthStore());
    sl.registerSingleton<SourceOrderPrefs>(await SourceOrderPrefs.open());
    sl.registerSingleton<SourceScoreStore>(await SourceScoreStore.open());
    sl.registerSingleton<AppMode>(const AppMode(isTv: false));

    activeSource = ActiveSourceCubit();
    modeCubit = await ContentModeCubit.create(activeSource);
    sl.registerSingleton<ActiveSourceCubit>(activeSource);
    sl.registerSingleton<ContentModeCubit>(modeCubit);

    sourceRepo = SourceRepository(
      manager: _FakeProviderManager(),
      csManager: csManager,
      aniManager: sl<AniyomiManager>(),
      activeSource: activeSource,
      prefs: sl<PlaybackPrefs>(),
      nuvioManager: nuvioManager,
      nuvioProvider: sl<NuvioProvider>(),
    );
    sl.registerSingleton<SourceRepository>(sourceRepo);
  });

  tearDown(() async {
    PinnedSources.notifier.value = const [];
    await modeCubit.close();
    await activeSource.close();
    await sl.reset();
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'SourceRepository & Auto Resolve provider list expose Nuvio plugins by plugin name when groupByRepo is disabled',
    () async {
      await nuvioManager.setGroupByRepo(false);
      final pickable = sourceRepo.pickableSources;
      expect(
        pickable.map((s) => s.id),
        containsAll(['nuvio:repo_secret:vid', 'nuvio:repo_secret:emb']),
      );
      expect(
        pickable.map((s) => s.id),
        isNot(contains('nuvio:repo_secret:off')),
      );
      expect(sourceRepo.displayName('nuvio:repo_secret:vid'), 'VidSrc');
      expect(sourceRepo.taggedName('nuvio:repo_secret:vid'), 'Nuvio · VidSrc');

      final autoList = sweepCandidates(ZKind.movie);
      expect(
        autoList.map((s) => s.id),
        containsAll(['nuvio:repo_secret:vid', 'nuvio:repo_secret:emb']),
      );

      final buckets = categorizedSources();
      final nuvioRows = buckets.movies
          .where((r) => r.id.startsWith('nuvio:'))
          .toList();
      expect(nuvioRows.map((r) => r.label), containsAll([
        'Nuvio · VidSrc',
        'Nuvio · AutoEmbed',
      ]));
      for (final row in nuvioRows) {
        expect(row.repo, isNull);
      }

      // Disabling global Nuvio toggle removes Nuvio from Auto Resolve and picker.
      await nuvioManager.setGlobalEnabled(false);
      expect(
        sweepCandidates(ZKind.movie).where((s) => s.id.startsWith('nuvio:')),
        isEmpty,
      );
      expect(
        categorizedSources().movies.where((r) => r.id.startsWith('nuvio:')),
        isEmpty,
      );
    },
  );

  testWidgets(
    'Source Picker renders Nuvio tab, displays Nuvio · <PluginName> without repo name when ungrouped, and supports long-press pin',
    (tester) async {
      await tester.runAsync(() => nuvioManager.setGroupByRepo(false));
      String? pickedId;
      var autoTapped = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  SourceSwitcher(
                    currentId: '',
                    onChanged: (_) {},
                  ).showPicker(
                    context,
                    autoSelected: true,
                    onAutoResolve: () => autoTapped = true,
                    onPick: (id) => pickedId = id,
                  );
                },
                child: const Text('Open Picker'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Picker'));
      await tester.pumpAndSettle();

      // Tabs: All, CloudStream, Nuvio
      expect(find.text('All'), findsOneWidget);
      expect(find.text('CloudStream'), findsOneWidget);
      expect(find.text('Nuvio'), findsOneWidget);

      // Plugin/source names shown, repo name NOT shown
      expect(find.text('Auto Resolve'), findsOneWidget);
      expect(find.text('Nuvio · VidSrc'), findsOneWidget);
      expect(find.text('Nuvio · AutoEmbed'), findsOneWidget);
      expect(find.text('Nuvio · DisabledPlugin'), findsNothing);
      expect(find.text('Hidden Repo Name'), findsNothing);

      // Switch to Nuvio tab
      await tester.tap(find.text('Nuvio'));
      await tester.pumpAndSettle();
      expect(find.text('Nuvio · VidSrc'), findsOneWidget);
      expect(find.text('Nuvio · AutoEmbed'), findsOneWidget);
      expect(find.text('CS · AniKoto'), findsNothing);
      expect(find.text('Hidden Repo Name'), findsNothing);

      // Long-press pins Nuvio plugin (use real gesture hold inside runAsync so
      // LongPressGestureRecognizer's timer fires and Hive write drains cleanly).
      await tester.runAsync(() async {
        final center = tester.getCenter(find.text('Nuvio · VidSrc'));
        final gesture = await tester.startGesture(center);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await gesture.up();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(PinnedSources.isPinned('nuvio:repo_secret:vid'), isTrue);

      // Tap selects the specific Nuvio plugin
      await tester.tap(find.text('Nuvio · VidSrc'));
      await tester.pumpAndSettle();
      expect(pickedId, 'nuvio:repo_secret:vid');
      expect(autoTapped, isFalse);
    },
  );

  testWidgets(
    'Source Picker grouped-by-repo mode (default true) shows one entry per repo with count, hides 0-enabled repos, and pins cleanly',
    (tester) async {
      expect(nuvioManager.groupByRepo, isTrue);

      final pickable = sourceRepo.pickableSources;
      expect(pickable.map((s) => s.id), contains('nuvio_repo:repo_secret'));
      expect(pickable.map((s) => s.id), isNot(contains('nuvio_repo:repo_empty')));
      expect(pickable.map((s) => s.id), isNot(contains('nuvio:repo_secret:vid')));
      expect(sourceRepo.hasSource('nuvio_repo:repo_secret'), isTrue);
      expect(sourceRepo.hasSource('nuvio_repo:repo_empty'), isFalse);
      expect(sourceRepo.hasSource('nuvio:repo_secret:vid'), isFalse);
      expect(sourceRepo.displayName('nuvio_repo:repo_secret'), 'Hidden Repo Name');

      String? pickedId;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  SourceSwitcher(
                    currentId: '',
                    onChanged: (_) {},
                  ).showPicker(
                    context,
                    autoSelected: true,
                    onAutoResolve: () {},
                    onPick: (id) => pickedId = id,
                  );
                },
                child: const Text('Open Picker'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Picker'));
      await tester.pumpAndSettle();

      // Switch to Nuvio tab.
      await tester.tap(find.text('Nuvio'));
      await tester.pumpAndSettle();

      expect(find.text('Nuvio · Hidden Repo Name'), findsOneWidget);
      expect(find.text('2 enabled'), findsOneWidget);
      expect(find.text('Nuvio · Empty Repo Name'), findsNothing);
      expect(find.text('Nuvio · VidSrc'), findsNothing);

      // Long-press pins the grouped repo entry.
      await tester.runAsync(() async {
        final center = tester.getCenter(find.text('Nuvio · Hidden Repo Name'));
        final gesture = await tester.startGesture(center);
        await Future<void>.delayed(const Duration(milliseconds: 600));
        await gesture.up();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(PinnedSources.isPinned('nuvio_repo:repo_secret'), isTrue);

      await tester.tap(find.text('Nuvio · Hidden Repo Name'));
      await tester.pumpAndSettle();
      expect(pickedId, 'nuvio_repo:repo_secret');

      // Flipping back restores individual plugin entries cleanly.
      await tester.runAsync(() => nuvioManager.setGroupByRepo(false));
      expect(sourceRepo.hasSource('nuvio_repo:repo_secret'), isFalse);
      expect(sourceRepo.hasSource('nuvio:repo_secret:vid'), isTrue);
    },
  );
}
