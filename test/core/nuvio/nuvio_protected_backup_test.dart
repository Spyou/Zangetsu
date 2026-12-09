import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/backup/backup_payload.dart';
import 'package:watch_app/core/backup/backup_service.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/core/stremio/stremio_backup_cipher.dart';

import '../backup/backup_service_test.dart'
    show
        FakeAddonBackup,
        FakeLibraryBackup,
        FakeSettingsBackup,
        FakeSourcesBackup;
import 'nuvio_manager_test.dart'
    show Adapter, base, manifest, manifestUrl, scraper;

const _secret = 'unique-scraper-secret-value';
const _password = 'my backup password';
const _bundles = {BackupBundle.sources, BackupBundle.settings};
const _passwordField = [
  {'key': 'token', 'type': 'password'},
];

class _Sources extends FakeSourcesBackup {
  _Sources(this.manager);
  final NuvioManager manager;

  @override
  Map<String, dynamic> build() => {'nuvioState': manager.exportBackup()};

  @override
  Future<List<String>> merge(Map<String, dynamic> data) async {
    await manager.restoreBackup(data['nuvioState'] as Map?);
    return [];
  }
}

class _CloudAddonBackup extends FakeAddonBackup {
  Map<String, dynamic>? sealed;

  @override
  Future<Map<String, dynamic>> sealNuvioSecrets(
    Map<String, dynamic> configuration,
  ) async {
    sealed = configuration;
    return {'format': 'stremio-server-v1', 'ciphertext': 'nuvio-opaque'};
  }

  @override
  Future<Map<String, dynamic>> decode(
    Map<String, dynamic> envelope, {
    String? password,
  }) => envelope['ciphertext'] == 'nuvio-opaque'
      ? Future.value(sealed!)
      : super.decode(envelope, password: password);
}

void main() {
  late Directory dir;
  late NuvioManager manager;
  late FakeSettingsBackup settings;
  late BackupService service;
  late String uid;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_protected_');
    Hive.init(dir.path);
    final adapter = Adapter()
      ..bodies[manifestUrl] = manifest([scraper('test')])
      ..bodies['$base/test.js'] = 'fixture';
    manager = NuvioManager(
      dio: Dio()..httpClientAdapter = adapter,
      scripts: NuvioScriptStore(directoryProvider: () async => dir),
    );
    await manager.init();
    await manager.addRepo(base);
    uid = manager.scrapers.single.uid;
    await manager.recordSettingsLayout(uid, _passwordField);
    await manager.saveSettings(uid, {'token': _secret});
    settings = FakeSettingsBackup();
    service = BackupService(
      _Sources(manager),
      FakeLibraryBackup(),
      settings,
      nuvio: manager,
    );
  });

  tearDown(() async {
    manager.dispose();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<Map<String, dynamic>> protected() =>
      service.buildProtected(_bundles, forFile: true, password: _password);

  Map<String, dynamic> sourceBundle(Map<String, dynamic> payload) =>
      (payload['bundles'] as Map)['sources'] as Map<String, dynamic>;

  test(
    'file protects secrets and restores them with the same password',
    () async {
      final payload = await protected();
      expect(jsonEncode(payload), isNot(contains(_secret)));
      expect(
        sourceBundle(payload)['nuvioSecrets']['format'],
        StremioBackupCipher.format,
      );
      await manager.saveSettings(uid, {});
      final report = await service.restore(
        payload,
        _bundles,
        password: _password,
      );
      expect(report.failures, isEmpty);
      expect(manager.settingsOf(uid), {'token': _secret});
    },
  );

  test(
    'wrong password reports the Nuvio error and restores settings',
    () async {
      final payload = await protected();
      await manager.saveSettings(uid, {});
      final report = await service.restore(
        payload,
        _bundles,
        password: 'wrong password',
      );
      expect(report.failures.single, contains('Incorrect backup password'));
      expect(settings.mergeCalled, isTrue);
      expect(manager.settingsOf(uid), isEmpty);
    },
  );

  test(
    'a combined file still restores other settings on a wrong password',
    () async {
      final addons = FakeAddonBackup();
      service = BackupService(
        _Sources(manager),
        FakeLibraryBackup(),
        settings,
        stremio: () => addons,
        nuvio: manager,
      );
      final payload = await protected();
      addons.wrongPassword = true;
      await manager.saveSettings(uid, {});
      final report = await service.restore(
        payload,
        _bundles,
        password: 'wrong password',
      );
      expect(report.failures, contains(contains('Incorrect backup password')));
      expect(settings.mergeCalled, isTrue);
      expect(addons.restored, isFalse);
      expect(manager.settingsOf(uid), isEmpty);
    },
  );

  test('cloud backup uses a separate sealed configuration', () async {
    final addons = _CloudAddonBackup();
    service = BackupService(
      _Sources(manager),
      FakeLibraryBackup(),
      settings,
      stremio: () => addons,
      nuvio: manager,
    );
    final payload = await service.buildProtected(_bundles);
    expect(jsonEncode(payload), isNot(contains(_secret)));
    expect(sourceBundle(payload)['nuvioSecrets']['ciphertext'], 'nuvio-opaque');
    expect(addons.sealed, {
      'nuvioPasswordSettings': {
        uid: {'token': _secret},
      },
    });
    await manager.saveSettings(uid, {});
    final report = await service.restore(payload, _bundles);
    expect(report.failures, isEmpty);
    expect(addons.restored, isTrue);
    expect(manager.settingsOf(uid), {'token': _secret});
  });

  test('plain and unprotected backups omit secrets', () async {
    final plain = service.build(_bundles);
    final file = await service.buildProtected(_bundles, forFile: true);
    for (final payload in [plain, file]) {
      expect(sourceBundle(payload).containsKey('nuvioSecrets'), isFalse);
      expect(jsonEncode(payload), isNot(contains(_secret)));
    }
  });

  test('a tampered envelope leaves saved values alone', () async {
    final payload = await protected();
    final envelope = sourceBundle(payload)['nuvioSecrets'] as Map;
    final ciphertext = base64Decode(envelope['ciphertext'] as String);
    ciphertext[0] ^= 1;
    envelope['ciphertext'] = base64Encode(ciphertext);
    await manager.saveSettings(uid, {'token': 'local value'});
    final report = await service.restore(
      payload,
      _bundles,
      password: _password,
    );
    expect(report.failures.single, contains('damaged Nuvio'));
    expect(manager.settingsOf(uid), {'token': 'local value'});
    expect(settings.mergeCalled, isTrue);
  });

  test(
    'a field that changed type stays private and is ignored on restore',
    () async {
      final payload = await protected();
      await manager.recordSettingsLayout(uid, const [
        {'key': 'token', 'type': 'text'},
      ]);
      expect(
        sourceBundle(await protected()).containsKey('nuvioSecrets'),
        isFalse,
      );
      await manager.saveSettings(uid, {'token': 'local value'});
      final report = await service.restore(
        payload,
        _bundles,
        password: _password,
      );
      expect(report.failures, isEmpty);
      expect(manager.settingsOf(uid), {'token': 'local value'});
    },
  );
}
