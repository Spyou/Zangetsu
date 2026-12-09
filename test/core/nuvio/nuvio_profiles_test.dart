import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';

import 'nuvio_manager_test.dart' show Adapter, manifest, scraper;

void main() {
  test(
    'profile lists own their installations and can read the primary list',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'nuvio_profiles_',
      );
      Hive.init(directory.path);
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      await ProfileSources.init();
      var current = kDefaultProfileId;
      final profiles = ProfileSources(activeProfileId: () => current);
      final adapter = Adapter();
      for (final name in ['primary', 'guest']) {
        adapter.bodies['https://$name.test/manifest.json'] = manifest([
          scraper(name),
        ]);
        adapter.bodies['https://$name.test/$name.js'] = 'fixture';
      }
      final manager = NuvioManager(
        dio: Dio()..httpClientAdapter = adapter,
        scripts: NuvioScriptStore(directoryProvider: () async => directory),
        profiles: profiles,
      );
      final primary = await manager.addRepo('primary.test');
      expect(manager.scrapers.single.id, 'primary');
      current = 'profile-two';
      expect(manager.repos.single.manifestUrl, primary.manifestUrl);
      await profiles.setUsesPrimary(current, false);
      expect(manager.scrapers, isEmpty);
      final guest = await manager.addRepo('guest.test');
      final uid = manager.scrapers.single.uid;
      expect(manager.repos.single.manifestUrl, guest.manifestUrl);
      expect(manager.hasTarget(nuvioScraperSourceId(uid)), isTrue);
      await profiles.setUsesPrimary(current, true);
      expect(manager.scrapers.single.id, 'primary');
      await profiles.setUsesPrimary(current, false);
      await manager.removeRepo(guest.manifestUrl);
      expect(manager.repos, isEmpty);
      final owners = profiles.exportLists()['owners'] as Map;
      expect(
        (owners[ProfileSources.nsNuvio] as Map)[nuvioScraperSourceId(uid)],
        isNull,
      );
      expect(
        (owners[ProfileSources.nsNuvioRepo] as Map)[nuvioRepoSourceId(
          guest.manifestUrl,
        )],
        isNull,
      );
      current = kDefaultProfileId;
      expect(manager.scrapers.single.id, 'primary');
    },
  );
}
