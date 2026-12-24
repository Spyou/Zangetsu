import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/mangayomi/mangayomi_manager.dart';
import 'package:watch_app/core/mihon/mihon_manager.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/provider/provider_repo_registry.dart';
import 'package:watch_app/core/ui/global_messenger.dart';
import 'package:watch_app/features/sources/provider_updates.dart';
import 'package:watch_app/features/sources/providers_hub_screen.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

const _repo = 'https://r.test/index.json';

/// Three outdated sources; 'b' fails to update and 'a' waits for [gate].
class _Registry implements ProviderRegistry {
  final versions = {'a': '1.0.0', 'b': '1.0.0', 'c': '1.0.0'};
  final installs = <String>[];
  Completer<void>? gate;

  @override
  List<ProviderRegistryEntry> getAll() => [
    for (final MapEntry(:key, :value) in versions.entries)
      ProviderRegistryEntry(
        name: key,
        url: 'https://r.test/$key.js',
        originRepoUrl: _repo,
        version: value,
      ),
  ];

  @override
  dynamic noSuchMethod(Invocation i) {
    if (i.memberName != #install) return super.noSuchMethod(i);
    final id = i.namedArguments[#sourceId] as String;
    expect(i.namedArguments[#claim], isFalse);
    installs.add(id);
    return _install(id, i.namedArguments[#version] as String);
  }

  Future<ProviderRegistryEntry> _install(String id, String version) async {
    if (id == 'a') await gate?.future;
    if (id == 'b') throw Exception('offline');
    versions[id] = version;
    return getAll().firstWhere((e) => e.name == id);
  }
}

class _Repos implements ProviderReposRegistry {
  @override
  List<ProviderRepo> getAll() => [
    ProviderRepo.fromJson({
      'url': _repo,
      'name': 'Repo',
      'sources': [
        for (final id in ['a', 'b', 'c', 'other'])
          {'id': id, 'name': id, 'version': '1.1.0', 'file': '$id.js'},
      ],
    }),
  ];

  @override
  String resolveFileUrl(ProviderRepo repo, RepoSource source) =>
      'https://r.test/${source.id}.js';

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final _good = Uri.parse('https://good.test/index.json');
final _down = Uri.parse('https://down.test/index.json');

MangayomiSource _reader(String version) => MangayomiSource(
  repository: _good,
  key: 'mg:1',
  id: 1,
  name: 'Reader',
  baseUrl: Uri.parse('https://reader.test'),
  codeUrl: Uri.parse('https://good.test/reader.js'),
  version: version,
  contentType: MangayomiContentType.manga,
  codeLanguage: MangayomiCodeLanguage.javascript,
  language: 'en',
  isNsfw: false,
);

/// 1.0.0 is installed, the repo has 1.1.0, and a second repo is down.
class _Mangayomi extends MangayomiExtensionService {
  _Mangayomi() : super(Directory('/unused'));
  int fetches = 0;

  @override
  Future<List<Uri>> repositories() async => [_down, _good];
  @override
  Future<List<InstalledMangayomiSource>> installed() async => [
    InstalledMangayomiSource(_reader('1.0.0'), File('/unused')),
  ];
  @override
  Future<List<MangayomiSource>> refreshRepository(Uri url) async {
    if (url == _down) throw const HttpException('offline');
    fetches++;
    return [_reader('1.1.0')];
  }
}

void main() {
  final sl = GetIt.instance;
  late _Registry registry;

  setUp(() {
    registry = _Registry();
    sl
      ..registerSingleton<AppMode>(const AppMode(isTv: false))
      ..registerSingleton<ProviderRegistry>(registry)
      ..registerSingleton<ProviderReposRegistry>(_Repos())
      ..registerSingleton<CloudStreamManager>(CloudStreamManager())
      ..registerSingleton<AniyomiManager>(AniyomiManager())
      ..registerSingleton<MihonManager>(MihonManager());
  });
  tearDown(sl.reset);

  testWidgets('Update all updates what is waiting and says what failed', (
    tester,
  ) async {
    registry.gate = Completer();
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: rootMessengerKey,
        home: const ProvidersHubScreen(),
      ),
    );
    expect(find.text('Update 3'), findsOneWidget);

    await tester.tap(find.text('Update all 3'));
    await tester.pump();
    expect(find.text('1 of 3'), findsOneWidget);
    expect(find.text('3 left'), findsOneWidget);
    expect(await updateProviders(), isNull, reason: 'already running');

    // Uninstalled while it runs: must not come back.
    registry.versions.remove('c');
    registry.gate!.complete();
    await tester.pumpAndSettle();

    expect(registry.installs, ['a', 'b']);
    expect(registry.versions, {'a': '1.1.0', 'b': '1.0.0'});
    expect(find.text('1 source updated, 1 could not be updated'), findsOne);
    expect(find.text('Update all 1'), findsOneWidget);
  });

  testWidgets('nothing waiting shows no Update button', (tester) async {
    registry.versions.updateAll((_, _) => '1.1.0');
    await tester.pumpWidget(const MaterialApp(home: ProvidersHubScreen()));
    expect(find.textContaining('Update'), findsNothing);
    // Its row and the total.
    expect(find.text('3 sources'), findsNWidgets(2));
  });

  testWidgets('opening the page looks for updates by itself', (tester) async {
    registry.versions.updateAll((_, _) => '1.1.0');
    final service = _Mangayomi();
    final manager = MangayomiManager(service);
    await manager.init();
    sl.registerSingleton<MangayomiManager>(manager);

    await tester.pumpWidget(const MaterialApp(home: ProvidersHubScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Update all 1'), findsOneWidget);

    await checkProviderUpdates();
    expect(service.fetches, 1, reason: 'not again on the next visit');
  });

  testWidgets("a row's button updates only its own provider", (tester) async {
    final manager = MangayomiManager(_Mangayomi());
    await manager.init();
    sl.registerSingleton<MangayomiManager>(manager);
    await tester.pumpWidget(const MaterialApp(home: ProvidersHubScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Update all 4'), findsOneWidget);

    await tester.tap(find.text('Update 3'));
    await tester.pumpAndSettle();
    expect(registry.installs, ['a', 'b', 'c']);
    // Still on the page, with b that failed and Mangayomi's own.
    expect(find.text('Update all 2'), findsOneWidget);
    expect(find.text('Update 1'), findsNWidgets(2));
  });

  for (final size in const [Size(320, 640), Size(820, 1180), Size(1280, 800)]) {
    testWidgets('fits ${size.width.toInt()} wide with large text', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final manager = MangayomiManager(_Mangayomi());
      await manager.init();
      sl.registerSingleton<MangayomiManager>(manager);
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: const TextScaler.linear(2)),
            child: child!,
          ),
          home: const ProvidersHubScreen(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Mangayomi'), findsOneWidget);
    });
  }
}
