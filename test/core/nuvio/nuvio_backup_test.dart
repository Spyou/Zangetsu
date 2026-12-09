import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';

import 'nuvio_manager_test.dart'
    show Adapter, base, manifest, manifestUrl, scraper;

void main() {
  late Directory dir;
  late Adapter adapter;
  late NuvioManager manager;
  late String uid;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_backup_');
    Hive.init(dir.path);
    adapter = Adapter()
      ..bodies[manifestUrl] = manifest([scraper('test')])
      ..bodies['$base/test.js'] = 'script content sentinel';
    manager = NuvioManager(
      dio: Dio()..httpClientAdapter = adapter,
      scripts: NuvioScriptStore(directoryProvider: () async => dir),
    );
    await manager.init();
    await manager.addRepo(base);
    uid = manager.scrapers.single.uid;
  });

  tearDown(() async {
    manager.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'exports only declared non-password settings and excludes scripts',
    () async {
      await manager.recordSettingsLayout(uid, const [
        {'key': 'region', 'type': 'text'},
        {'key': 'secret', 'type': 'password'},
      ]);
      await manager.saveSettings(uid, {
        'region': 'US',
        'secret': 'redacted',
        'unknown': 'excluded',
      });
      final backup = manager.exportBackup();
      expect(backup['settings'], {
        uid: {'region': 'US'},
      });
      expect(jsonEncode(backup), isNot(contains('redacted')));
      expect(jsonEncode(backup), isNot(contains('script content sentinel')));
    },
  );

  test('exports no saved values until the settings layout is known', () async {
    await manager.saveSettings(uid, {'secret': 'redacted'});
    expect(manager.exportBackup()['settings'], isEmpty);
  });

  test(
    'keeps previously password-typed values private across layout changes',
    () async {
      await manager.recordSettingsLayout(uid, const [
        {'key': 'secret', 'type': 'password'},
      ]);
      await manager.saveSettings(uid, {'secret': 'redacted'});
      await manager.refresh(manifestUrl);
      await manager.recordSettingsLayout(uid, const [
        {'key': 'secret', 'type': 'text'},
      ]);
      expect(manager.exportBackup()['settings'], isEmpty);
    },
  );

  test(
    'absent and malformed backup fields leave existing state intact',
    () async {
      final before = manager.exportBackup();
      await manager.restoreBackup(null);
      await manager.restoreBackup({
        'globalEnabled': 'false',
        'repos': 1,
        'settings': [],
      });
      expect(manager.exportBackup(), before);
    },
  );

  test(
    'restore downloads missing scripts and restores user flags and settings',
    () async {
      await manager.recordSettingsLayout(uid, const [
        {'key': 'region', 'type': 'text'},
      ]);
      await manager.saveSettings(uid, {'region': 'US'});
      await manager.setScraperEnabled(uid, false);
      await manager.setGlobalEnabled(false);
      final backup = manager.exportBackup();

      final restoreDir = await dir.createTemp('restore_');
      final restored = NuvioManager(
        dio: Dio()..httpClientAdapter = adapter,
        reposBox: await Hive.openBox<Map>('restore_repos'),
        scrapersBox: await Hive.openBox<Map>('restore_scrapers'),
        prefsBox: await Hive.openBox<dynamic>('restore_prefs'),
        scripts: NuvioScriptStore(directoryProvider: () async => restoreDir),
      );
      addTearDown(restored.dispose);
      adapter.requested.clear();
      await restored.restoreBackup(backup);
      expect(adapter.requested, [manifestUrl, '$base/test.js']);
      expect(restored.repos.single.manifestUrl, manifestUrl);
      expect(restored.scrapers.single.enabled, isFalse);
      expect(restored.globalEnabled, isFalse);
      expect(restored.settingsOf(uid), {'region': 'US'});
      expect(await restored.scriptOf(uid), 'script content sentinel');
    },
  );
}
