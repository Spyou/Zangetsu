import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

/// Stremio addons per profile: stored once, owned per profile.
class _Secrets implements StremioSecretStore {
  final values = <String, String>{};
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
}

Future<http.Response> _server(http.Request r) async => http.Response(
  jsonEncode({
    'id': 'org.test.addon',
    'version': '1.0.0',
    'name': 'Test Addon',
    'resources': ['stream'],
    'types': ['movie'],
    'catalogs': <Object>[],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

void main() {
  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;
  late StremioManager manager;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('stremio-profiles');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
    await sources.setUsesPrimary('p2', false);
    manager = StremioManager(
      client: StremioClient(httpClient: MockClient(_server)),
      secrets: _Secrets(),
      profiles: sources,
    );
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  const url = 'https://addon.example/manifest.json';

  test('an addon the main profile installs is not in the other list', () async {
    await manager.install(url);
    expect(manager.installations, hasLength(1));
    active = 'p2';
    expect(manager.installations, isEmpty);
  });

  test('installing the same addon in another profile just turns it on, no '
      'duplicate', () async {
    final first = await manager.install(url);
    active = 'p2';
    final again = await manager.install(url);
    expect(again.id, first.id);
    expect(manager.installations, hasLength(1));
  });

  test('removing in one profile keeps it for the other', () async {
    final a = await manager.install(url);
    active = 'p2';
    await manager.install(url);
    await manager.remove(a.id); // p2 leaves
    expect(manager.installations, isEmpty);
    active = kDefaultProfileId;
    expect(manager.installations, hasLength(1));
    expect(manager.byId(a.id), isNotNull);
    await manager.remove(a.id); // last owner
    expect(manager.byId(a.id), isNull);
  });

  test('switching it off in one profile leaves it on in the other', () async {
    final a = await manager.install(url);
    active = 'p2';
    await manager.install(url);
    await manager.setEnabled(a.id, false);
    expect(manager.installations.single.enabled, isFalse);
    active = kDefaultProfileId;
    expect(manager.installations.single.enabled, isTrue);
  });

  test('a profile on the main list cannot change it', () async {
    await manager.install(url);
    active = 'p3'; // uses primary by default
    expect(
      () => manager.install('https://other.example/manifest.json'),
      throwsA(isA<StremioInstallException>()),
    );
  });

  test('account sync describes the main list and leaves other profiles '
      'alone', () async {
    final mine = await manager.install(url);
    active = 'p2';
    final theirs = await manager.install(
      'https://private.example/manifest.json',
    );
    active = kDefaultProfileId;

    final exported = await manager.exportConfiguration();
    final ids = [
      for (final i in exported['installations'] as List)
        (i as Map)['metadata']['id'],
    ];
    expect(ids, contains(mine.id));
    expect(ids, isNot(contains(theirs.id)), reason: 'not the main list');

    // The account replaces the main list; p2's private addon must survive.
    await manager.restoreConfiguration(exported, merge: false);
    active = 'p2';
    expect(manager.installations.map((i) => i.id), contains(theirs.id));
  });
}
