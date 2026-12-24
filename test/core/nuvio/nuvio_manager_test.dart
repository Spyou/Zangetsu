import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';

const base = 'https://example.com/repo';
const manifestUrl = '$base/manifest.json';

Map<String, Object> scraper(
  String id, [
  Map<String, Object> fields = const {},
]) => {'id': id, 'name': id, 'version': '1', 'filename': '$id.js', ...fields};

String manifest(List<Object?> entries) =>
    jsonEncode({'name': 'Repo', 'version': '1', 'scrapers': entries});

class Adapter implements HttpClientAdapter {
  final bodies = <String, String>{};
  final requested = <String>[];
  Completer<void>? hold;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final url = options.uri.toString();
    requested.add(url);
    if (url.endsWith('.js')) await hold?.future;
    final body = bodies[url];
    return ResponseBody.fromString(body ?? '', body == null ? 404 : 200);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory dir;
  late NuvioManager manager;
  late Adapter adapter;
  late DateTime now;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_manager_test_');
    Hive.init(dir.path);
    adapter = Adapter();
    now = DateTime.utc(2026, 12, 9);
    manager = NuvioManager(
      dio: Dio()..httpClientAdapter = adapter,
      scripts: NuvioScriptStore(directoryProvider: () async => dir),
      clock: () => now,
    );
    await manager.init();
  });

  tearDown(() async {
    manager.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'installs usable scripts, filters platforms and rejects duplicates',
    () async {
      adapter.bodies[manifestUrl] = manifest([
        scraper('ok'),
        scraper('failed'),
        scraper('ios', {
          'supportedPlatforms': ['ios'],
        }),
      ]);
      adapter.bodies['$base/ok.js'] = 'code';
      final repo = await manager.addRepo(base);
      expect(repo.error, contains('failed'));
      expect(manager.repos.single.manifestUrl, manifestUrl);
      expect(manager.scrapers.single.id, 'ok');
      expect(await manager.scriptOf(manager.scrapers.single.uid), 'code');
      expect(adapter.requested, isNot(contains('$base/ios.js')));
      await expectLater(
        manager.addRepo('$base/'),
        throwsA(isA<NuvioManifestException>()),
      );
    },
  );

  test(
    'skips malformed entries and rejects a manifest with no valid entries',
    () async {
      adapter.bodies[manifestUrl] = manifest([null, scraper('ok')]);
      adapter.bodies['$base/ok.js'] = 'code';
      await manager.addRepo(base);
      expect(manager.scrapers.single.id, 'ok');

      await manager.removeRepo(manifestUrl);
      adapter.bodies[manifestUrl] = manifest([
        null,
        {'id': 'bad'},
      ]);
      await expectLater(
        manager.addRepo(base),
        throwsA(isA<NuvioManifestException>()),
      );
      expect(manager.repos, isEmpty);
    },
  );

  test('a repo with only failed script downloads leaves no state', () async {
    adapter.bodies[manifestUrl] = manifest([scraper('missing')]);
    await expectLater(
      manager.addRepo(base),
      throwsA(isA<NuvioManifestException>()),
    );
    expect(manager.repos, isEmpty);
    expect(manager.scrapers, isEmpty);
  });

  test('a switch flipped during a refresh works at once and stays', () async {
    final names = [for (var i = 0; i < 7; i++) 's$i'];
    adapter.bodies[manifestUrl] = manifest([
      for (final n in names)
        scraper(n, {
          'contentLanguage': ['en'],
        }),
    ]);
    for (final n in names) {
      adapter.bodies['$base/$n.js'] = 'code $n';
    }
    await manager.addRepo(base);
    expect(manager.scrapers.map((s) => s.id), unorderedEquals(names));
    expect(manager.scrapers.first.languages, ['en']);
    final uid = manager.scrapers.firstWhere((s) => s.id == 's6').uid;
    expect(await manager.scriptOf(uid), 'code s6');

    adapter.requested.clear();
    adapter.hold = Completer();
    final refresh = manager.refresh(manifestUrl);
    while (adapter.requested.length < 6) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await manager
        .setScraperEnabled(uid, false)
        .timeout(const Duration(seconds: 2));
    bool on() => manager.scrapers.firstWhere((s) => s.uid == uid).enabled;
    expect(on(), isFalse);
    adapter.hold!.complete();
    await refresh;
    expect(on(), isFalse);
    expect(manager.scrapers, hasLength(7));
  });

  test('refresh honors both user and manifest disable flags', () async {
    adapter.bodies[manifestUrl] = manifest([scraper('user'), scraper('repo')]);
    adapter.bodies['$base/user.js'] = 'code';
    adapter.bodies['$base/repo.js'] = 'code';
    await manager.addRepo(base);
    await manager.setScraperEnabled(
      manager.scrapers.singleWhere((s) => s.id == 'user').uid,
      false,
    );
    adapter.bodies[manifestUrl] = manifest([
      scraper('user'),
      scraper('repo', {'enabled': false}),
    ]);
    await manager.refresh(manifestUrl);
    expect(manager.scrapers.map((entry) => entry.enabled), [false, false]);
    expect(
      manager.scrapers.singleWhere((s) => s.id == 'repo').manifestEnabled,
      isFalse,
    );
  });

  test(
    'refreshes incomplete repos immediately and stale repos after six hours',
    () async {
      adapter.bodies[manifestUrl] = manifest([
        scraper('ok'),
        scraper('missing'),
      ]);
      adapter.bodies['$base/ok.js'] = 'code';
      await manager.addRepo(base);
      adapter.bodies['$base/missing.js'] = 'code';
      await manager.refreshDue();
      expect(manager.scrapers, hasLength(2));
      adapter.requested.clear();
      now = now.add(const Duration(hours: 6));
      await manager.refreshDue();
      expect(adapter.requested, isEmpty);
      now = now.add(const Duration(seconds: 1));
      await manager.refreshDue();
      expect(adapter.requested, contains(manifestUrl));
    },
  );

  test(
    'round-trips settings and removes all repo state with long URL keys',
    () async {
      final longBase = '$base/${'a' * 400}';
      final url = '$longBase/manifest.json';
      adapter.bodies[url] = manifest([scraper('ok')]);
      adapter.bodies['$longBase/ok.js'] = 'code';
      await manager.addRepo(longBase);
      final uid = manager.scrapers.single.uid;
      await manager.saveSettings(uid, {'region': 'US'});
      expect(manager.settingsOf(uid), {'region': 'US'});
      expect(manager.enabledScrapersFor('tv'), hasLength(1));
      await manager.setGlobalEnabled(false);
      expect(manager.hasEnabledScrapers, isFalse);
      expect(manager.enabledScrapersFor('tv'), isEmpty);
      for (final name in ['nuvio_repos', 'nuvio_scrapers']) {
        expect(
          Hive.box<Map>(name).keys.single.toString().length,
          lessThanOrEqualTo(255),
        );
      }
      await manager.removeRepo(url);
      expect(manager.repos, isEmpty);
      expect(manager.scrapers, isEmpty);
      expect(manager.settingsOf(uid), isEmpty);
      expect(await manager.scriptOf(uid), isNull);
    },
  );
}
