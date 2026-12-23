// The screen itself is shared and covered in aniyomi_sources_screen_test.dart.
// This is what Zangetsu sources add: saved repo lists, a switch, 18+ hidden by
// the privacy setting, and repos with a name of their own.
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/provider/provider_downloader.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/provider/provider_repo_registry.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/zangetsu_sources_screen.dart';

const _repo = 'https://raw.githubusercontent.com/alice/js/main/index.json';

class _Loader implements ProviderRuntimeLoader {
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
  void setSettings(String sourceId, Map<String, dynamic> s) {}
  @override
  void remove(String id) {}
}

class _Fetcher implements ProviderJsFetcher {
  bool offline = false;
  @override
  Future<CachedProvider> fetch({
    required String name,
    required String url,
    bool force = false,
  }) async => offline
      ? throw StateError('offline')
      : CachedProvider(
          name: name,
          jsCode: '//',
          url: url,
          fetchedAt: DateTime.now(),
        );
  @override
  Future<void> remove(String name) async {}
}

/// Serves [manifest], or fails when it is null. A real request never finishes
/// under the test clock.
class _Repos extends ProviderReposRegistry {
  _Repos() : super(dio: Dio());
  Map<String, dynamic>? manifest = _manifest();

  @override
  Future<ProviderRepo> fetchAndCache(
    String url, {
    String? customName,
    bool claim = true,
  }) async {
    if (manifest == null) throw ProviderRepoException('offline');
    final repo = ProviderRepo.fromJson({...manifest!, 'url': url});
    await Hive.box<Map>(ProviderReposRegistry.boxName).put(url, repo.toJson());
    return repo;
  }
}

Map<String, dynamic> _manifest({String version = '1.0.0'}) => {
  'name': 'Alice Sources',
  'sources': [
    {'id': 'one', 'name': 'One', 'version': version, 'file': 'one.js'},
    {'id': 'zwei', 'name': 'Zwei', 'lang': 'hi', 'file': 'zwei.js'},
    {'id': 'adult', 'name': 'Adult', 'nsfw': true, 'file': 'adult.js'},
  ],
};

void main() {
  late _Repos repos;
  late _Fetcher fetcher;
  late ProviderRegistry registry;
  late ActiveSourceCubit active;

  // In memory: real file writes never finish under the test clock.
  setUpAll(() async {
    await Hive.openBox<Map>(ProviderRegistry.boxName, bytes: Uint8List(0));
    await Hive.openBox<Map>(ProviderReposRegistry.boxName, bytes: Uint8List(0));
    await Hive.openBox(PlaybackPrefs.boxName, bytes: Uint8List(0));
  });
  tearDownAll(Hive.close);

  setUp(() async {
    await Hive.box<Map>(ProviderRegistry.boxName).clear();
    await Hive.box<Map>(ProviderReposRegistry.boxName).clear();
    await PlaybackPrefs().setNsfwSources(false);
    repos = _Repos();
    fetcher = _Fetcher();
    active = ActiveSourceCubit();
    registry = ProviderRegistry(downloader: fetcher, manager: _Loader());
    sl
      ..registerSingleton<AppMode>(const AppMode(isTv: false))
      ..registerSingleton<PlaybackPrefs>(PlaybackPrefs())
      ..registerSingleton<ProviderRegistry>(registry)
      ..registerSingleton<ProviderReposRegistry>(repos);
  });
  tearDown(() async {
    await active.close();
    await sl.reset();
  });

  Future<void> install({bool enabled = true}) async {
    await registry.install(
      sourceId: 'one',
      fileUrl: 'https://x.test/one.js',
      repoUrl: _repo,
      displayName: 'One',
    );
    final key = ProviderRegistry.providerKey(_repo, 'one');
    if (!enabled) await registry.setEnabled(key, false);
  }

  Future<void> pump(WidgetTester tester, {bool openToRepos = false}) async {
    await repos.fetchAndCache(_repo);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: ZangetsuSourcesScreen(openToRepos: openToRepos),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('a repo goes by its own name and hides 18+ sources', (
    tester,
  ) async {
    await pump(tester, openToRepos: true);
    await tap(tester, find.text('Alice Sources'));
    expect(find.text('One'), findsOneWidget);
    // Every language: these lists have no filter.
    expect(find.text('Hindi • v1.0.0'), findsOneWidget);
    expect(find.byTooltip('Languages'), findsNothing);
    expect(find.text('Adult'), findsNothing);
    await tap(tester, find.text('Install').first);
    expect(registry.getAll().single.name, 'one');
  });

  testWidgets('switches a source off and makes one active', (tester) async {
    await install();
    await pump(tester);
    expect(find.text('English • v1.0.0'), findsOneWidget);
    await tap(tester, find.text('One'));
    expect(active.state, 'one');
    await tap(tester, find.byType(Switch));
    expect(registry.getAll().single.enabled, isFalse);
  });

  testWidgets('offers an update, and says when it failed', (tester) async {
    await install(enabled: false);
    repos.manifest = _manifest(version: '1.0.1');
    await pump(tester);
    // The update takes the switch's place; that moves to the menu.
    expect(find.byType(Switch), findsNothing);
    await tap(tester, find.byTooltip('More').first);
    expect(find.text('Turn on'), findsOneWidget);
    await tester.tapAt(const Offset(200, 20));
    await tester.pumpAndSettle();

    fetcher.offline = true;
    await tap(tester, find.text('Update'));
    expect(registry.getAll().single.version, '1.0.0');
    expect(find.textContaining('offline'), findsOneWidget);

    fetcher.offline = false;
    await tap(tester, find.text('Update'));
    expect(registry.getAll().single.version, '1.0.1');
    expect(registry.getAll().single.enabled, isFalse);
  });

  testWidgets('a failed install is not listed as installed', (tester) async {
    fetcher.offline = true;
    await pump(tester, openToRepos: true);
    await tap(tester, find.text('Alice Sources'));
    await tap(tester, find.text('Install').first);
    expect(registry.getAll(), isEmpty);
    expect(find.text('Install'), findsNWidgets(2));
  });

  testWidgets('shows the saved list without a connection', (tester) async {
    await install();
    await repos.fetchAndCache(_repo);
    repos.manifest = null;
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: const ZangetsuSourcesScreen(openToRepos: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 of 3 installed'), findsOneWidget);
  });

  testWidgets('uninstalls, and removes the repo', (tester) async {
    await install();
    await pump(tester);
    await tap(tester, find.byTooltip('More').first);
    expect(find.text('Source settings'), findsOneWidget);
    await tap(tester, find.text('Uninstall'));
    await tap(tester, find.text('Uninstall').last);
    expect(registry.getAll(), isEmpty);

    await tap(tester, find.text('Repositories'));
    await tap(tester, find.text('Alice Sources'));
    await tap(tester, find.byTooltip('More').last);
    await tap(tester, find.text('Remove repo'));
    await tap(tester, find.text('Remove').last);
    expect(repos.getAll(), isEmpty);
    expect(find.textContaining('No repos added yet'), findsOneWidget);
  });
}
