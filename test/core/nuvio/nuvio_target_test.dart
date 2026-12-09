import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';

import 'nuvio_manager_test.dart' show Adapter, manifest, scraper;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('target keys are stable, bounded and safe', () {
    const uid = 'https://example.test/中文?token=AbC:/scraper';
    final scraperId = nuvioScraperSourceId(uid);
    final repoId = nuvioRepoSourceId(uid);
    expect(scraperId, matches(r'^nuvio:[0-9a-f]{32}$'));
    expect(repoId, matches(r'^nuvio_repo:[0-9a-f]{32}$'));
    expect(nuvioScraperSourceId(uid), scraperId);
    expect(nuvioScraperSourceId('${uid}x'), isNot(scraperId));
    expect(parseNuvioTarget(scraperId)?.scraperUid, scraperId.split(':').last);
    expect(parseNuvioTarget(repoId)?.repoKey, repoId.split(':').last);
    expect(parseNuvioTarget('nuvio'), (scraperUid: null, repoKey: null));
    expect(isNuvioId(repoId), isTrue);
    expect(isNuvioId('nuvio:/unsafe'), isFalse);
  });

  test(
    'targets select only their enabled scrapers and respect global off',
    () async {
      final directory = await Directory.systemTemp.createTemp('nuvio_targets_');
      Hive.init(directory.path);
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      final adapter = Adapter();
      for (final (repo, ids) in [
        ('a', ['one', 'two']),
        ('b', ['three']),
      ]) {
        final prefix = 'https://$repo.test';
        adapter.bodies['$prefix/manifest.json'] = manifest(
          ids.map(scraper).toList(),
        );
        for (final id in ids) {
          adapter.bodies['$prefix/$id.js'] =
              "module.exports.getStreams = () => [{url:'https://video.test/$id'}];";
        }
      }
      final manager = NuvioManager(
        dio: Dio()..httpClientAdapter = adapter,
        scripts: NuvioScriptStore(directoryProvider: () async => directory),
      );
      final runtime = NuvioRuntime(
        fetch: (_) async => throw StateError('Unexpected fetch'),
      );
      addTearDown(runtime.dispose);
      final provider = NuvioProvider(
        manager: manager,
        runtime: runtime,
        tvEpisodes: (_) async => [],
      );
      final a = await manager.addRepo('a.test');
      await manager.addRepo('b.test');
      final one = manager.scrapers.singleWhere((s) => s.id == 'one');
      final two = manager.scrapers.singleWhere((s) => s.id == 'two');
      final id = nuvioScraperSourceId(one.uid);
      final repoId = nuvioRepoSourceId(a.manifestUrl);
      const movie = 'nuvio://movie/42';
      expect(
        (await provider.forSource(id).getVideoSources(movie)).map((v) => v.url),
        ['https://video.test/one'],
      );
      expect(
        (await provider.forSource(repoId).getVideoSources(movie))
            .map((v) => v.url)
            .toSet(),
        {'https://video.test/one', 'https://video.test/two'},
      );
      await manager.setScraperEnabled(one.uid, false);
      expect(manager.hasTarget(id), isFalse);
      expect(await provider.forSource(id).getVideoSources(movie), isEmpty);
      await manager.setScraperEnabled(two.uid, false);
      expect(manager.hasTarget(repoId), isFalse);
      expect(manager.hasTarget(nuvioSourceId), isTrue);
      await manager.setGlobalEnabled(false);
      expect([id, repoId, nuvioSourceId].any(manager.hasTarget), isFalse);
    },
  );
}
