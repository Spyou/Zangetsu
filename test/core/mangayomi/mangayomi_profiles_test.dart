import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/mangayomi/mangayomi_manager.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

/// Mangayomi per profile: a source's code is installed once, each profile owns
/// its own sources and repos, and the code goes with the last owner.
MangayomiSource _source(Uri repo, int id) => MangayomiSource(
  repository: repo,
  key: 'mg:${repo.host}:$id',
  id: id,
  name: 'Src$id',
  baseUrl: Uri.parse('https://src$id.example'),
  codeUrl: Uri.parse('https://cdn.example/src$id.js'),
  version: '1.0.0',
  contentType: MangayomiContentType.values[1],
  codeLanguage: MangayomiCodeLanguage.javascript,
  language: 'en',
  isNsfw: false,
);

class _FakeService extends MangayomiExtensionService {
  _FakeService() : super(Directory('/unused'));

  final List<Uri> repos = [];
  final Map<String, InstalledMangayomiSource> items = {};
  int installs = 0;

  @override
  Future<List<Uri>> repositories() async => List.of(repos);
  @override
  Future<List<InstalledMangayomiSource>> installed() async =>
      items.values.toList();
  @override
  Future<List<MangayomiSource>> addRepository(Uri url) async {
    if (!repos.contains(url)) repos.add(url);
    return const [];
  }

  @override
  Future<void> removeRepository(Uri url) async => repos.remove(url);
  @override
  Future<InstalledMangayomiSource> install(MangayomiSource source) async {
    installs++;
    return items[source.key] = InstalledMangayomiSource(
      source,
      File('/unused/${source.id}.js'),
    );
  }

  @override
  Future<void> uninstall(String key) async => items.remove(key);
  @override
  void dispose() {}
}

void main() {
  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;
  late _FakeService service;
  late MangayomiManager manager;
  final repo = Uri.parse('https://repo.example/index.json');

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mg-profiles');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
    service = _FakeService();
    manager = MangayomiManager(service, profiles: sources);
    await manager.init();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  List<String> keys() =>
      manager.installed.map((i) => i.source.key).toList()..sort();

  test('a profile with its own list sees only what it installs', () async {
    await sources.setUsesPrimary('p2', false);
    await manager.install(_source(repo, 1)); // main profile
    active = 'p2';
    expect(keys(), isEmpty);
    await manager.install(_source(repo, 2));
    expect(keys(), ['mg:repo.example:2']);
    expect(manager.all.map((p) => p.sourceId), ['mg:repo.example:2']);
    active = kDefaultProfileId;
    expect(keys(), ['mg:repo.example:1']);
  });

  test('installing what another profile has needs no download', () async {
    await manager.install(_source(repo, 1));
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await manager.install(_source(repo, 1));
    expect(
      service.installs,
      1,
      reason: 'the second profile just switched it on',
    );
    expect(keys(), ['mg:repo.example:1']);
  });

  test('the code goes only with the last owner', () async {
    await manager.install(_source(repo, 1));
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await manager.install(_source(repo, 1));
    await manager.uninstall('mg:repo.example:1');
    expect(keys(), isEmpty);
    expect(service.items, isNotEmpty, reason: 'still on the device');
    active = kDefaultProfileId;
    await manager.uninstall('mg:repo.example:1');
    expect(service.items, isEmpty);
  });

  test('repos are per profile and dropped with their last owner', () async {
    await manager.addRepository(repo); // main profile
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    expect(manager.repositories, isEmpty);
    await manager.addRepository(repo); // already on the device
    expect(manager.repositories, [repo]);
    await manager.removeRepository(repo);
    expect(manager.repositories, isEmpty);
    expect(service.repos, [repo], reason: 'the main profile still has it');
    active = kDefaultProfileId;
    await manager.removeRepository(repo);
    expect(service.repos, isEmpty);
  });

  test('a profile on the main list cannot change anything', () async {
    await manager.install(_source(repo, 1));
    active = 'p3'; // uses primary
    expect(
      () => manager.install(_source(repo, 2)),
      throwsA(isA<SourcesLockedException>()),
    );
    expect(
      () => manager.uninstall('mg:repo.example:1'),
      throwsA(isA<SourcesLockedException>()),
    );
    expect(
      () => manager.addRepository(repo),
      throwsA(isA<SourcesLockedException>()),
    );
  });
}
