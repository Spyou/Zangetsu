import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';

class _MapHttpAdapter implements HttpClientAdapter {
  _MapHttpAdapter(this.routes);

  final Map<String, ({int status, String body})> routes;

  @override
  void close({bool force = false}) {}

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final hit = routes[options.uri.toString()];
    if (hit == null) {
      return ResponseBody.fromString('Not Found', 404);
    }
    return ResponseBody.fromString(hit.body, hit.status);
  }
}

void main() {
  late Directory tempDir;
  late Directory scriptDir;
  late NuvioScriptStore scriptStore;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('nuvio_mgr_test_');
    scriptDir = Directory('${tempDir.path}${Platform.pathSeparator}scripts');
    await scriptDir.create(recursive: true);
    Hive.init(tempDir.path);
    scriptStore = NuvioScriptStore(directoryProvider: () async => scriptDir);
  });

  tearDown(() async {
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test(
    'addRepo, toggle persistence, refresh preservation, and removeRepo',
    () async {
      const manifestUrl = 'https://repo.test/manifest.json';
      final routes = <String, ({int status, String body})>{
        manifestUrl: (
          status: 200,
          body: jsonEncode({
            'name': 'Test Repo',
            'version': '1.0.0',
            'scrapers': [
              {
                'id': 'alpha',
                'name': 'Alpha',
                'filename': 'alpha.js',
                'version': '1.0.0',
                'supportedTypes': ['movie', 'series'],
              },
              {
                'id': 'beta',
                'name': 'Beta',
                'filename': 'beta.js',
                'version': '1.0.0',
                'supportedTypes': ['tv'],
              },
            ],
          }),
        ),
        'https://repo.test/alpha.js': (
          status: 200,
          body: 'module.exports = { getStreams: () => [] };',
        ),
        'https://repo.test/beta.js': (
          status: 200,
          body: 'module.exports = { getStreams: () => [] };',
        ),
      };

      final dio = Dio()..httpClientAdapter = _MapHttpAdapter(routes);
      final mgr = NuvioManager(dio: dio, scriptStore: scriptStore);
      await mgr.init();

      final added = await mgr.addRepo(manifestUrl);
      expect(added.repo.name, 'Test Repo');
      expect(mgr.repos, hasLength(1));
      expect(mgr.scrapers, hasLength(2));

      final alpha = mgr.scrapers.firstWhere((s) => s.manifestId == 'alpha');
      final beta = mgr.scrapers.firstWhere((s) => s.manifestId == 'beta');
      expect(await scriptStore.hasScript(alpha.uid), isTrue);
      expect(await scriptStore.readScript(alpha.uid), contains('getStreams'));

      // Disable beta and flip global toggle off then back on across restart.
      await mgr.setScraperEnabled(beta.uid, false);
      await mgr.setGlobalEnabled(false);
      expect(mgr.enabledScrapers, isEmpty);

      await Hive.close();
      Hive.init(tempDir.path);
      final reloaded = NuvioManager(dio: dio, scriptStore: scriptStore);
      await reloaded.init();
      expect(reloaded.globalEnabled, isFalse);
      expect(reloaded.scraperByUid(beta.uid)?.enabled, isFalse);

      await reloaded.setGlobalEnabled(true);
      expect(reloaded.enabledScrapersFor('tv').map((s) => s.uid), [alpha.uid]);
      expect(reloaded.enabledScrapersFor('movie').map((s) => s.uid), [
        alpha.uid,
      ]);

      // Refresh updates alpha, keeps beta disabled state, removes gamma, drops beta? No:
      // keep beta disabled & replace alpha v2 + drop beta? Test removing beta cleanly!
      routes[manifestUrl] = (
        status: 200,
        body: jsonEncode({
          'name': 'Test Repo',
          'version': '1.1.0',
          'scrapers': [
            {
              'id': 'alpha',
              'name': 'Alpha Updated',
              'filename': 'alpha.js',
              'version': '2.0.0',
              'supportedTypes': ['movie'],
            },
            {
              'id': 'gamma',
              'name': 'Gamma New',
              'filename': 'gamma.js',
              'version': '1.0.0',
              'supportedTypes': ['tv'],
            },
          ],
        }),
      );
      routes['https://repo.test/alpha.js'] = (
        status: 200,
        body: '/* v2 */ module.exports = { getStreams: () => [] };',
      );
      routes['https://repo.test/gamma.js'] = (
        status: 200,
        body: 'module.exports = { getStreams: () => [] };',
      );

      // Disable alpha before refresh to prove existing per-scraper toggle stays false.
      await reloaded.setScraperEnabled(alpha.uid, false);
      final refreshed = await reloaded.refreshRepo(added.repo.id);
      expect(refreshed.repo.version, '1.1.0');
      expect(reloaded.scraperByUid(alpha.uid)?.enabled, isFalse);
      expect(reloaded.scraperByUid(alpha.uid)?.version, '2.0.0');
      expect(await scriptStore.readScript(alpha.uid), contains('/* v2 */'));
      expect(reloaded.scraperByUid(beta.uid), isNull);
      expect(await scriptStore.hasScript(beta.uid), isFalse);
      expect(reloaded.scrapers.map((s) => s.manifestId), contains('gamma'));

      // Backup round-trip & lazy re-download when script deleted from disk.
      final snapshot = reloaded.exportBackupState();
      await reloaded.removeRepo(added.repo.id);
      expect(reloaded.repos, isEmpty);
      expect(reloaded.scrapers, isEmpty);
      expect(await scriptStore.hasScript(alpha.uid), isFalse);

      await reloaded.restoreBackupState(snapshot);
      expect(reloaded.repos, hasLength(1));
      expect(reloaded.scraperByUid(alpha.uid)?.enabled, isFalse);
      final lazyLoaded = await reloaded.loadScript(
        reloaded.scraperByUid(alpha.uid)!,
      );
      expect(lazyLoaded, contains('/* v2 */'));
    },
  );

  test(
    'groupByRepo and enableInStremioMode persist across restarts, profiles, and backup',
    () async {
      await ProfileSources.init();
      var currentProfile = 'default';
      final profiles = ProfileSources(activeProfileId: () => currentProfile);
      await profiles.setUsesPrimary('kid', false);

      final dio = Dio();
      final mgr = NuvioManager(
        dio: dio,
        scriptStore: scriptStore,
        profiles: profiles,
      );
      await mgr.init();

      // Defaults on fresh install.
      expect(mgr.groupByRepo, isTrue);
      expect(mgr.enableInStremioMode, isFalse);
      expect(mgr.maxConcurrentPlugins, NuvioManager.defaultConcurrentPlugins);

      await mgr.setGroupByRepo(false);
      await mgr.setEnableInStremioMode(true);
      await mgr.setMaxConcurrentPlugins(6);
      expect(mgr.groupByRepo, isFalse);
      expect(mgr.enableInStremioMode, isTrue);
      expect(mgr.maxConcurrentPlugins, 6);

      // Concurrency clamps cleanly to 1..10.
      await mgr.setMaxConcurrentPlugins(0);
      expect(mgr.maxConcurrentPlugins, NuvioManager.minConcurrentPlugins);
      await mgr.setMaxConcurrentPlugins(99);
      expect(mgr.maxConcurrentPlugins, NuvioManager.maxConcurrentPluginsLimit);
      await mgr.setMaxConcurrentPlugins(5);

      // Independent profile keeps its own settings.
      currentProfile = 'kid';
      profiles.profileChanged();
      expect(mgr.groupByRepo, isTrue);
      expect(mgr.enableInStremioMode, isFalse);
      await mgr.setGroupByRepo(false);
      expect(mgr.groupByRepo, isFalse);
      expect(mgr.enableInStremioMode, isFalse);

      // Persist across Hive.close() + re-init.
      currentProfile = 'default';
      profiles.profileChanged();
      final backup = mgr.exportBackupState();

      await Hive.close();
      Hive.init(tempDir.path);
      await ProfileSources.init();
      final profiles2 = ProfileSources(activeProfileId: () => currentProfile);
      final reloaded = NuvioManager(
        dio: dio,
        scriptStore: scriptStore,
        profiles: profiles2,
      );
      await reloaded.init();
      expect(reloaded.groupByRepo, isFalse);
      expect(reloaded.enableInStremioMode, isTrue);
      expect(reloaded.maxConcurrentPlugins, 5);

      currentProfile = 'kid';
      profiles2.profileChanged();
      expect(reloaded.groupByRepo, isFalse);
      expect(reloaded.enableInStremioMode, isFalse);

      // Wiping & restoring from backup restores both flags and profile maps.
      await reloaded.restoreBackupState(null, replaceExisting: true);
      currentProfile = 'default';
      profiles2.profileChanged();
      expect(reloaded.groupByRepo, isTrue);
      expect(reloaded.enableInStremioMode, isFalse);
      expect(
        reloaded.maxConcurrentPlugins,
        NuvioManager.defaultConcurrentPlugins,
      );

      await reloaded.restoreBackupState(backup);
      expect(reloaded.groupByRepo, isFalse);
      expect(reloaded.enableInStremioMode, isTrue);
      expect(reloaded.maxConcurrentPlugins, 5);
      currentProfile = 'kid';
      profiles2.profileChanged();
      expect(reloaded.groupByRepo, isFalse);
      expect(reloaded.enableInStremioMode, isFalse);

      reloaded.dispose();
      mgr.dispose();
    },
  );
}
