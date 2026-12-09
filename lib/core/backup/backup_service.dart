import 'package:flutter/foundation.dart';

import '../nuvio/nuvio_manager.dart';
import '../stremio/stremio_backup.dart';
import '../stremio/stremio_backup_cipher.dart';

import 'backup_payload.dart';
import 'sources_backup.dart';
import 'library_backup.dart';
import 'notifications_backup.dart';
import 'settings_backup.dart';

class RestoreReport {
  const RestoreReport({required this.restored, required this.failures});
  final Set<BackupBundle> restored;
  final List<String> failures;
  bool get hasFailures => failures.isNotEmpty;
}

class BackupService {
  BackupService(
    this._sources,
    this._library,
    this._settings, {
    DateTime Function()? now,
    Future<void> Function()? authorize,
    StremioBackup Function()? stremio,
    NotificationsBackup? notifications,
    NuvioManager? nuvio,
    NuvioSettingsLayout? nuvioSettingsLayout,
  }) : _now = now ?? DateTime.now,
       _authorize = authorize,
       _stremio = stremio,
       _notifications = notifications,
       _nuvio = nuvio,
       _nuvioSettingsLayout = nuvioSettingsLayout;
  final StremioBackup Function()? _stremio;
  final NuvioManager? _nuvio;
  final NuvioSettingsLayout? _nuvioSettingsLayout;
  final SourcesBackup _sources;
  final LibraryBackup _library;
  final SettingsBackup _settings;
  final NotificationsBackup? _notifications;
  final DateTime Function() _now;
  final Future<void> Function()? _authorize;
  bool _authorized = false;

  Future<void> authorize() async {
    _authorized = false;
    await _authorize?.call();
    _authorized = true;
  }

  Map<String, dynamic> build(Set<BackupBundle> bundles) {
    if (_authorize != null && !_authorized) {
      throw StateError(
        'Profile authorization is required before exporting a backup',
      );
    }
    _authorized = false;
    final out = <BackupBundle, Map<String, dynamic>>{};
    if (bundles.contains(BackupBundle.sources)) {
      out[BackupBundle.sources] = _sources.build();
    }
    if (bundles.contains(BackupBundle.library)) {
      out[BackupBundle.library] = _library.build();
    }
    if (bundles.contains(BackupBundle.settings)) {
      out[BackupBundle.settings] = _settings.build();
    }
    if (bundles.contains(BackupBundle.notifications) &&
        _notifications != null) {
      out[BackupBundle.notifications] = _notifications.build();
    }
    return wrapPayload(out, createdAtIso: _now().toUtc().toIso8601String());
  }

  Future<Map<String, dynamic>> buildProtected(
    Set<BackupBundle> bundles, {
    String? password,
    bool forFile = false,
  }) async {
    final payload = build(bundles);
    if (bundles.contains(BackupBundle.sources) && _stremio != null) {
      final envelope = await _stremio().encode(
        password: password,
        forFile: forFile,
      );
      (payload['bundles']['sources'] as Map)['stremio'] = envelope;
    }
    if (_nuvio != null && bundles.contains(BackupBundle.sources) &&
        (forFile ? password?.isNotEmpty == true : _stremio != null)) {
      final settings = await _nuvio.exportPasswordSettings(
        loadLayout: _nuvioSettingsLayout,
      );
      if (settings.isNotEmpty) {
        final configuration = {'nuvioPasswordSettings': settings};
        try {
          (payload['bundles']['sources'] as Map)['nuvioSecrets'] = forFile
              ? await StremioBackupCipher.encrypt(configuration, password!)
              : await _stremio!().sealNuvioSecrets(configuration);
        } catch (e) {
          // Optional extra: a failed seal must never fail the whole backup.
          debugPrint('[backup] Nuvio passwords not included: $e');
        }
      }
    }
    return payload;
  }

  Future<RestoreReport> restore(
    Map<String, dynamic> payload,
    Set<BackupBundle> bundles, {
    String? password,
  }) async {
    await authorize();
    _authorized = false;
    final data = unwrapPayload(
      payload,
    ); // throws BackupFormatException on bad app/version
    Map<String, dynamic>? addonConfiguration;
    Future<void> Function(Map<String, dynamic>)? restoreAddons;
    final envelope = data[BackupBundle.sources]?['stremio'];
    final nuvioEnvelope = data[BackupBundle.sources]?['nuvioSecrets'];
    final combinedFile = _nuvio != null &&
        nuvioEnvelope is Map &&
        nuvioEnvelope['format'] == StremioBackupCipher.format &&
        envelope is Map &&
        envelope['format'] == StremioBackupCipher.format;
    final failures = <String>[];
    if (bundles.contains(BackupBundle.sources) && envelope != null) {
      if (_stremio == null || envelope is! Map) {
        throw const BackupFormatException(
          'This build cannot restore the addon backup.',
        );
      }
      restoreAddons = _stremio().guardedRestore();
      try {
        final configuration = await _stremio().decode(
          Map<String, dynamic>.from(envelope),
          password: password,
        );
        await _stremio().validate(configuration);
        addonConfiguration = configuration;
      } on StremioBackupException {
        if (!combinedFile) rethrow;
        failures.add(
          'Stremio addons could not be restored. Current addons were kept.',
        );
      }
    }
    final restored = <BackupBundle>{};
    for (final b in bundles) {
      final d = data[b];
      if (d == null) continue;
      switch (b) {
        case BackupBundle.sources:
          failures.addAll(await _sources.merge(d));
          if (addonConfiguration != null) {
            try {
              await restoreAddons!(addonConfiguration);
            } catch (_) {
              failures.add(
                'Stremio addons could not be restored. Current addons were kept.',
              );
            }
          }
          if (_nuvio != null && nuvioEnvelope != null) {
            try {
              await _restoreNuvioSecrets(nuvioEnvelope, password);
            } catch (_) {
              failures.add(
                nuvioEnvelope is Map &&
                    nuvioEnvelope['format'] == StremioBackupCipher.format
                    ? 'Incorrect backup password or damaged Nuvio password backup.'
                    : 'Nuvio passwords could not be restored.',
              );
            }
          }
          restored.add(b);
        case BackupBundle.library:
          await _library.merge(d);
          restored.add(b);
        case BackupBundle.settings:
          await _settings.merge(d);
          restored.add(b);
        case BackupBundle.notifications:
          final n = _notifications;
          if (n == null) continue;
          failures.addAll(await n.merge(d));
          restored.add(b);
      }
    }
    // A restore rewrites sources, library and settings at once. Unlogged, the
    // result looks like the app spontaneously changing state — which is how it
    // read in a shared log until the bundles were named here.
    debugPrint(
      '[backup] restore · ${restored.map((b) => b.name).join(", ")} '
      '· ${failures.length} failed',
    );
    return RestoreReport(restored: restored, failures: failures);
  }

  Future<void> _restoreNuvioSecrets(Object envelope, String? password) async {
    final data = Map<String, dynamic>.from(envelope as Map);
    final configuration = data['format'] == StremioBackupCipher.format
        ? await StremioBackupCipher.decrypt(data, password ?? '')
        : await _stremio!().decode(data);
    await _nuvio!.restorePasswordSettings(
      configuration['nuvioPasswordSettings'] as Map,
      loadLayout: _nuvioSettingsLayout,
    );
  }
}
