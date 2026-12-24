// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../hive/hive_key.dart';
import '../hive/safe_box.dart';
import '../profiles/profile_scope.dart';
import '../profiles/profile_sources.dart';
import 'nuvio_models.dart';
import 'nuvio_script_store.dart';

typedef NuvioSettingsLayout =
    Future<List<Map<String, dynamic>>> Function(
      String script,
      String uid,
      Map<String, dynamic> settings,
    );

class NuvioRepo {
  const NuvioRepo({
    required this.manifestUrl,
    required this.name,
    this.version,
    this.description,
    required this.lastUpdatedMs,
    this.error,
  });

  factory NuvioRepo._fromMap(Map row) => NuvioRepo(
    manifestUrl: row['url'] as String,
    name: row['name'] as String,
    version: row['version'] as String?,
    description: row['description'] as String?,
    lastUpdatedMs: row['lastUpdatedMs'] as int,
    error: row['error'] as String?,
  );

  final String manifestUrl;
  final String name;
  final String? version;
  final String? description;
  final int lastUpdatedMs;
  final String? error;
}

class NuvioScraper {
  const NuvioScraper({
    required this.uid,
    required this.repoUrl,
    required this.id,
    required this.name,
    required this.version,
    required this.filename,
    required this.supportedTypes,
    required this.enabled,
    required this.manifestEnabled,
    required this.hasSettings,
    this.logo,
    this.description,
    this.languages = const [],
  });

  factory NuvioScraper._fromMap(Map row) => NuvioScraper(
    uid: row['uid'] as String,
    repoUrl: row['repoUrl'] as String,
    id: row['id'] as String,
    name: row['name'] as String,
    version: row['version'] as String,
    filename: row['filename'] as String,
    supportedTypes: List<String>.unmodifiable(row['supportedTypes'] as List),
    enabled: row['manifestEnabled'] == true && row['userEnabled'] == true,
    manifestEnabled: row['manifestEnabled'] as bool,
    hasSettings: row['hasSettings'] as bool,
    logo: row['logo'] as String?,
    description: row['description'] as String?,
    // Missing until the repo's next refresh on installs from before this.
    languages: List<String>.unmodifiable(
      row['contentLanguage'] as List? ?? const [],
    ),
  );

  final String uid;
  final String repoUrl;
  final String id;
  final String name;
  final String version;
  final String filename;
  final List<String> supportedTypes;
  final bool enabled;
  final bool manifestEnabled;
  final bool hasSettings;
  final String? logo;
  final String? description;
  final List<String> languages;
}

class NuvioManager extends ChangeNotifier {
  NuvioManager({
    required Dio dio,
    Box<Map>? reposBox,
    Box<Map>? scrapersBox,
    Box<dynamic>? prefsBox,
    NuvioScriptStore? scripts,
    String platform = 'android',
    DateTime Function()? clock,
    this.profiles,
  }) : _dio = dio,
       _repos = reposBox,
       _scrapers = scrapersBox,
       _prefs = prefsBox,
       _scripts = scripts ?? NuvioScriptStore(),
       _platform = platform,
       _clock = clock ?? DateTime.now;

  final ProfileSources? profiles;
  final Dio _dio;
  final NuvioScriptStore _scripts;
  final String _platform;
  final DateTime Function() _clock;
  Box<Map>? _repos;
  Box<Map>? _scrapers;
  Box<dynamic>? _prefs;
  Future<void>? _init;
  Future<void> _pending = Future.value();
  int _revision = 0;

  Future<void> init() => _init ??= _open();

  Future<void> _open() async {
    _repos ??= await openBoxSafely<Map>('nuvio_repos');
    _scrapers ??= await openBoxSafely<Map>('nuvio_scrapers');
    _prefs ??= await openBoxSafely<dynamic>('nuvio_prefs');
  }

  int get revision => profiles == null
      ? _revision
      : Object.hash(_revision, profiles!.revision.value);
  bool get globalEnabled => _prefs?.get('enabled', defaultValue: true) == true;

  static const int maxConcurrentPluginsLimit = 10;
  static const int defaultConcurrentPlugins = 3;

  /// Scrapers grouped under their repo in the Nuvio screen and the picker.
  bool get groupByRepo =>
      _prefs?.get('groupByRepo', defaultValue: false) == true;

  /// Nuvio group in the Stremio link sheet. Off until the viewer asks for it.
  bool get enableInStremioMode =>
      _prefs?.get('enableInStremioMode', defaultValue: false) == true;

  int get maxConcurrentPlugins =>
      _clampConcurrency(_prefs?.get('maxConcurrentPlugins'));

  static int _clampConcurrency(Object? raw) =>
      (raw is num ? raw.toInt() : defaultConcurrentPlugins).clamp(
        1,
        maxConcurrentPluginsLimit,
      );
  Iterable<NuvioRepo> get _allRepos =>
      _repos?.values.map(NuvioRepo._fromMap) ?? const [];
  Iterable<NuvioScraper> get _allScrapers =>
      _scrapers?.values.map(NuvioScraper._fromMap) ?? const [];

  bool _repoVisible(String url) =>
      profiles?.isVisible(ProfileSources.nsNuvioRepo, nuvioRepoSourceId(url)) ??
      true;

  List<NuvioRepo> get repos =>
      _allRepos.where((repo) => _repoVisible(repo.manifestUrl)).toList();

  List<NuvioScraper> get scrapers {
    final scope = profiles;
    if (scope == null) return _allScrapers.toList();
    return [
      for (final row in _scrapers?.values ?? const <Map>[])
        if (_repoVisible(row['repoUrl'] as String) &&
            scope.isVisible(
              ProfileSources.nsNuvio,
              nuvioScraperSourceId(row['uid'] as String),
            ))
          NuvioScraper._fromMap({
            ...row,
            'userEnabled': scope.effective() == kDefaultProfileId
                ? row['userEnabled']
                : !scope.isOff(
                    ProfileSources.nsNuvio,
                    nuvioScraperSourceId(row['uid'] as String),
                  ),
          }),
    ];
  }

  bool get hasEnabledScrapers =>
      globalEnabled &&
      scrapers.any(
        (s) => s.enabled && (_supports(s, 'movie') || _supports(s, 'tv')),
      );

  List<NuvioScraper> enabledScrapersFor(String type) => globalEnabled
      ? scrapers.where((s) => s.enabled && _supports(s, type)).toList()
      : [];

  String? targetName(String sourceId) {
    if (sourceId == nuvioSourceId) return 'Nuvio Plugins';
    if (!isNuvioId(sourceId)) return null;
    for (final repo in repos) {
      if (nuvioRepoSourceId(repo.manifestUrl) == sourceId) return repo.name;
    }
    for (final scraper in scrapers) {
      if (nuvioScraperSourceId(scraper.uid) == sourceId) return scraper.name;
    }
    return null;
  }

  bool hasTarget(String sourceId) => sourceId == nuvioSourceId
      ? hasEnabledScrapers
      : targetScrapersFor('movie', sourceId).isNotEmpty ||
            targetScrapersFor('tv', sourceId).isNotEmpty;

  List<NuvioScraper> targetScrapersFor(String type, String sourceId) {
    if (!isNuvioId(sourceId)) return [];
    final enabled = enabledScrapersFor(type);
    if (sourceId == nuvioSourceId) return enabled;
    return [
      for (final scraper in enabled)
        if (nuvioScraperSourceId(scraper.uid) == sourceId ||
            nuvioRepoSourceId(scraper.repoUrl) == sourceId)
          scraper,
    ];
  }

  static bool _supports(NuvioScraper s, String type) => NuvioScraperInfo(
    id: s.id,
    name: s.name,
    version: s.version,
    filename: s.filename,
    supportedTypes: s.supportedTypes,
  ).supportsType(type);

  Future<T> _write<T>(Future<T> Function() action) {
    final result = _pending.then((_) async {
      await init();
      return action();
    });
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  /// For the switches: a repo refresh can hold [_write] for a while, and they
  /// shouldn't wait for it. Only for a read and put with nothing in between.
  Future<void> _writeNow(Future<void> Function() action) async {
    await init();
    await action();
  }

  void _changed() {
    _revision++;
    notifyListeners();
  }

  void _requireOwnList() {
    if (profiles?.isLocked == true) throw const SourcesLockedException();
  }

  Future<NuvioRepo> addRepo(String rawUrl) => _write(() async {
    _requireOwnList();
    final url = normalizeNuvioManifestUrl(rawUrl);
    final before = _repos!.get(hiveKey(url));
    if (before != null && _repoVisible(url)) {
      throw const NuvioManifestException('Repository is already installed.');
    }
    final repo = before == null
        ? await _install(url)
        : NuvioRepo._fromMap(before);
    final scope = profiles;
    if (scope != null) {
      await scope.addOwner(
        ProfileSources.nsNuvioRepo,
        nuvioRepoSourceId(url),
        alreadyOnDevice: before != null,
      );
      for (final scraper in _allScrapers.where((s) => s.repoUrl == url)) {
        await scope.addOwner(
          ProfileSources.nsNuvio,
          nuvioScraperSourceId(scraper.uid),
          alreadyOnDevice: before != null,
        );
      }
      _changed();
    }
    return repo;
  });

  Future<void> refresh(String manifestUrl) => _write(() async {
    await _refresh(manifestUrl);
  });

  Future<void> _refresh(String url) async {
    final key = hiveKey(url);
    final previous = _repos!.get(key);
    if (previous == null) return;
    try {
      await _install(url);
    } on NuvioManifestException catch (error) {
      await _repos!.put(key, {...previous, 'error': error.message});
      _changed();
    }
  }

  Future<void> refreshDue() => _write(() async {
    final cutoff = _clock()
        .subtract(const Duration(hours: 6))
        .millisecondsSinceEpoch;
    for (final repo in _allRepos) {
      final count = _allScrapers
          .where((s) => s.repoUrl == repo.manifestUrl)
          .length;
      final reported =
          _repos!.get(hiveKey(repo.manifestUrl))?['scraperCount'] as int;
      if (repo.lastUpdatedMs < cutoff || count < reported) {
        await _refresh(repo.manifestUrl);
      }
    }
  });

  Future<NuvioRepo> _install(String url) async {
    final uri = Uri.parse(url);
    final manifest = NuvioManifest.parse(await _download(uri));
    final entries = <String, NuvioScraperInfo>{
      for (final s in manifest.scrapers)
        if (s.supportsPlatform(_platform)) nuvioScraperUid(url, s.id): s,
    };
    final list = entries.entries.toList();
    final hashes = <String?>[];
    for (var i = 0; i < list.length; i += _downloadsAtOnce) {
      hashes.addAll(
        await Future.wait([
          for (final MapEntry(key: uid, value: scraper)
              in list.skip(i).take(_downloadsAtOnce))
            _installScript(uid, uri, scraper.filename),
        ]),
      );
    }
    final rows = <String, Map>{};
    final failures = <String>[];
    for (final (i, MapEntry(key: uid, value: scraper)) in list.indexed) {
      final scriptHash = hashes[i];
      if (scriptHash == null) {
        failures.add(scraper.name);
        continue;
      }
      rows[hiveKey(uid)] = {
        'uid': uid,
        'repoUrl': url,
        'id': scraper.id,
        'name': scraper.name,
        'version': scraper.version,
        'filename': scraper.filename,
        'description': scraper.description,
        'supportedTypes': scraper.supportedTypes,
        'contentLanguage': scraper.contentLanguage,
        'manifestEnabled': scraper.enabled,
        'scriptHash': scriptHash,
        'hasSettings': scraper.hasSettings,
        'logo': scraper.logo,
      };
    }
    final error = failures.isEmpty
        ? null
        : 'Could not download: ${failures.join(', ')}';
    if (rows.isEmpty) {
      throw NuvioManifestException(
        error ?? 'No scrapers support this platform.',
      );
    }
    final removed = _allScrapers
        .where((s) => s.repoUrl == url && !entries.containsKey(s.uid))
        .toList();
    final row = {
      'url': url,
      'name': manifest.name,
      'version': manifest.version,
      'description': manifest.description,
      'lastUpdatedMs': _clock().millisecondsSinceEpoch,
      'scraperCount': entries.length,
      'error': error,
    };
    final scope = profiles;
    if (scope != null && _repos!.containsKey(hiveKey(url))) {
      final owners = scope.owners(
        ProfileSources.nsNuvioRepo,
        nuvioRepoSourceId(url),
      );
      await scope.importLists({
        'version': 1,
        'owners': {
          ProfileSources.nsNuvio: {
            for (final entry in rows.entries)
              if (!_scrapers!.containsKey(entry.key))
                nuvioScraperSourceId(entry.value['uid'] as String): owners,
          },
        },
      });
    }
    // Read only now: a switch may have been flipped during the download.
    await _scrapers!.putAll({
      for (final MapEntry(:key, value: row) in rows.entries)
        key: {...row, ..._keptOnUpdate(_scrapers!.get(key), row['scriptHash'])},
    });
    await _repos!.put(hiveKey(url), row);
    await _deleteScrapers(removed);
    _changed();
    return NuvioRepo._fromMap(row);
  }

  static const _downloadsAtOnce = 5;

  /// Downloads and saves one script. Gives its hash, or null when it failed.
  Future<String?> _installScript(String uid, Uri repo, String filename) async {
    try {
      final code = await _download(repo.resolve(filename));
      if (code.trim().isEmpty) return null;
      await _scripts.write(uid, code);
      return sha256.convert(utf8.encode(code)).toString();
    } on NuvioManifestException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// What a scraper keeps from its [previous] row when its repo is refreshed.
  static Map _keptOnUpdate(Map? previous, Object? scriptHash) => {
    'userEnabled': previous?['userEnabled'] ?? true,
    if (previous?['fieldTypes'] case final Map types) 'fieldTypes': types,
    if (previous?['scriptHash'] == scriptHash &&
        previous?['currentFieldTypes'] is Map)
      'currentFieldTypes': previous!['currentFieldTypes'],
  };

  Future<String> _download(Uri uri) async {
    if ((uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      throw const NuvioManifestException('Invalid download URL.');
    }
    try {
      final response = await _dio.getUri<ResponseBody>(
        uri,
        options: Options(responseType: ResponseType.stream),
      );
      final data = BytesBuilder(copy: false);
      await for (final chunk in response.data!.stream) {
        if (data.length + chunk.length > 2 * 1024 * 1024) {
          throw const NuvioManifestException('Download exceeds 2 MiB.');
        }
        data.add(chunk);
      }
      return utf8.decode(data.takeBytes());
    } on DioException {
      throw const NuvioManifestException('Repository download failed.');
    } on FormatException {
      throw const NuvioManifestException('Download is not valid UTF-8.');
    }
  }

  Future<void> _deleteScrapers(List<NuvioScraper> removed) async {
    final uids = removed.map((s) => s.uid);
    await _scripts.deleteAll(uids);
    await _scrapers!.deleteAll(uids.map(hiveKey));
    await _prefs!.deleteAll(uids.map(_settingsKey));
    if (profiles case final scope?) {
      for (final uid in uids) {
        await scope.dropKey(ProfileSources.nsNuvio, nuvioScraperSourceId(uid));
      }
    }
  }

  Future<void> removeRepo(String manifestUrl) => _write(() async {
    _requireOwnList();
    if (!_repoVisible(manifestUrl)) return;
    final installed = _allScrapers
        .where((s) => s.repoUrl == manifestUrl)
        .toList();
    final scope = profiles;
    if (scope != null) {
      for (final scraper in installed) {
        final id = nuvioScraperSourceId(scraper.uid);
        if (scope.isVisible(ProfileSources.nsNuvio, id)) {
          await scope.removeOwner(ProfileSources.nsNuvio, id);
        }
      }
      if (!await scope.removeOwner(
        ProfileSources.nsNuvioRepo,
        nuvioRepoSourceId(manifestUrl),
      )) {
        _changed();
        return;
      }
    }
    await _deleteScrapers(installed);
    await _repos!.delete(hiveKey(manifestUrl));
    _changed();
  });

  Future<void> setGlobalEnabled(bool v) => _writeNow(() async {
    await _prefs!.put('enabled', v);
    _changed();
  });

  Future<void> setGroupByRepo(bool v) => _writeNow(() async {
    await _prefs!.put('groupByRepo', v);
    _changed();
  });

  Future<void> setEnableInStremioMode(bool v) => _writeNow(() async {
    await _prefs!.put('enableInStremioMode', v);
    _changed();
  });

  Future<void> setMaxConcurrentPlugins(int n) => _writeNow(() async {
    await _prefs!.put('maxConcurrentPlugins', _clampConcurrency(n));
    _changed();
  });

  Future<void> setScraperEnabled(String uid, bool v) => _writeNow(() async {
    _requireOwnList();
    final scope = profiles;
    if (scope != null) {
      if (!scrapers.any((s) => s.uid == uid)) return;
      if (scope.effective() != kDefaultProfileId) {
        await scope.setOff(
          ProfileSources.nsNuvio,
          nuvioScraperSourceId(uid),
          !v,
        );
        _changed();
        return;
      }
    }
    final key = hiveKey(uid);
    final row = _scrapers!.get(key);
    if (row == null) return;
    await _scrapers!.put(key, {...row, 'userEnabled': v});
    _changed();
  });

  Future<String?> scriptOf(String uid) => _scripts.read(uid);

  static String _settingsKey(String uid) => hiveKey('settings:$uid');

  Map<String, dynamic> settingsOf(String uid) {
    final values = _prefs?.get(_settingsKey(uid));
    return values is Map ? Map<String, dynamic>.from(values) : {};
  }

  Future<void> saveSettings(String uid, Map<String, dynamic> values) =>
      _write(() async {
        await _prefs!.put(_settingsKey(uid), values);
        _changed();
      });
  String redactTesterText(String text) {
    for (final scraper in scrapers) {
      final fields = _scrapers?.get(hiveKey(scraper.uid))?['fieldTypes'];
      if (fields is! Map) continue;
      for (final entry in settingsOf(scraper.uid).entries) {
        final value = entry.value;
        if (fields[entry.key] == 'password' &&
            value is String &&
            value.isNotEmpty) {
          text = text.replaceAll(value, '•••');
        }
      }
    }
    return text;
  }

  static const _exportableTypes = {'text', 'select', 'toggle', 'number'};

  Future<void> recordSettingsLayout(
    String uid,
    List<Map<String, dynamic>> fields,
  ) => _write(() async {
    final key = hiveKey(uid);
    final row = _scrapers!.get(key);
    if (row == null) return;
    await _saveSettingsLayout(key, row, fields);
  });

  Future<void> _saveSettingsLayout(
    String key,
    Map row,
    List<Map<String, dynamic>> fields,
  ) async {
    final oldTypes = row['fieldTypes'] as Map? ?? const {};
    final currentTypes = <String, String>{};
    final types = <String, String>{
      // A saved password remains private if a plugin changes the field type.
      for (final entry in oldTypes.entries)
        if (entry.value == 'password') entry.key as String: 'password',
    };
    for (final field in fields) {
      final id = field['key'];
      final type = field['type'];
      if (id is! String || id.isEmpty || type is! String) continue;
      currentTypes[id] = type;
      if (type == 'password' ||
          (_exportableTypes.contains(type) && !types.containsKey(id))) {
        types[id] = type;
      }
    }
    await _scrapers!.put(key, {
      // Not [row]: a switch may have been flipped since it was read.
      ...?_scrapers!.get(key),
      'fieldTypes': types,
      'currentFieldTypes': currentTypes,
    });
  }

  Future<Map<String, dynamic>> exportPasswordSettings({
    NuvioSettingsLayout? loadLayout,
  }) async {
    final passwords = <String, dynamic>{};
    for (final row in (_scrapers?.values ?? const <Map>[]).toList()) {
      final uid = row['uid'] as String;
      final values = settingsOf(uid);
      final savedTypes = row['fieldTypes'];
      if (savedTypes is! Map ||
          !values.keys.any((key) => savedTypes[key] == 'password')) {
        continue;
      }
      final types = await _passwordFieldTypes(uid, row, loadLayout);
      final secrets = {
        for (final entry in values.entries)
          if (types[entry.key] == 'password' && entry.value is String)
            entry.key: entry.value,
      };
      if (secrets.isNotEmpty) passwords[uid] = secrets;
    }
    return passwords;
  }

  Future<void> restorePasswordSettings(
    Map raw, {
    NuvioSettingsLayout? loadLayout,
  }) => _write(() async {
    var changed = false;
    for (final entry in raw.entries) {
      final uid = entry.key;
      final values = entry.value;
      if (uid is! String || values is! Map) continue;
      final key = hiveKey(uid);
      final row = _scrapers!.get(key);
      if (row == null) continue;
      final types = await _passwordFieldTypes(uid, row, loadLayout);
      final valid = <String, dynamic>{
        for (final value in values.entries)
          if (value.key is String &&
              value.value is String &&
              types[value.key] == 'password')
            value.key as String: value.value,
      };
      if (valid.isEmpty) continue;
      // Record the type before writing any secrets so plain export stays safe.
      await _saveSettingsLayout(key, row, [
        for (final field in types.entries)
          {'key': field.key, 'type': field.value},
      ]);
      await _prefs!.put(_settingsKey(uid), {...settingsOf(uid), ...valid});
      changed = true;
    }
    if (changed) _changed();
  });

  Future<Map> _passwordFieldTypes(
    String uid,
    Map row,
    NuvioSettingsLayout? loadLayout,
  ) async {
    if (row['currentFieldTypes'] case final Map types) return types;
    if (loadLayout == null || row['hasSettings'] != true) return const {};
    final script = await scriptOf(uid);
    if (script == null) return const {};
    final fields = await loadLayout(script, uid, settingsOf(uid));
    return {
      for (final field in fields)
        if (field['key'] is String && field['type'] is String)
          field['key']: field['type'],
    };
  }

  static bool _portableValue(Object? value) =>
      value is String || value is bool || (value is num && value.isFinite);

  Map<String, dynamic> exportBackup() {
    final disabled = <String>[];
    final settings = <String, Map<String, dynamic>>{};
    for (final row in _scrapers?.values ?? const <Map>[]) {
      final uid = row['uid'] as String;
      if (row['userEnabled'] == false) disabled.add(uid);
      final types = row['fieldTypes'];
      if (types is! Map) continue;
      final values = <String, dynamic>{
        for (final entry in settingsOf(uid).entries)
          if (_exportableTypes.contains(types[entry.key]) &&
              _portableValue(entry.value))
            entry.key: entry.value,
      };
      if (values.isNotEmpty) settings[uid] = values;
    }
    return {
      'globalEnabled': globalEnabled,
      'groupByRepo': groupByRepo,
      'enableInStremioMode': enableInStremioMode,
      'maxConcurrentPlugins': maxConcurrentPlugins,
      'repos': [
        for (final repo in _allRepos)
          {'url': repo.manifestUrl, 'name': repo.name},
      ],
      'disabledScrapers': disabled,
      'settings': settings,
    };
  }

  Future<void> restoreBackup(Map? raw) async {
    if (raw == null) return;
    await _write(() async {
      final repos = raw['repos'];
      if (repos is List) {
        for (final entry in repos.whereType<Map>()) {
          final value = entry['url'];
          if (value is! String) continue;
          try {
            final url = normalizeNuvioManifestUrl(value);
            if (!_repos!.containsKey(hiveKey(url))) await _install(url);
          } on NuvioManifestException {
            continue;
          }
        }
      }

      var changed = false;
      if (raw['globalEnabled'] case final bool enabled) {
        await _prefs!.put('enabled', enabled);
        changed = true;
      }
      if (raw['groupByRepo'] case final bool v) {
        await _prefs!.put('groupByRepo', v);
        changed = true;
      }
      if (raw['enableInStremioMode'] case final bool v) {
        await _prefs!.put('enableInStremioMode', v);
        changed = true;
      }
      if (raw['maxConcurrentPlugins'] case final num v) {
        await _prefs!.put('maxConcurrentPlugins', _clampConcurrency(v));
        changed = true;
      }
      final disabled = raw['disabledScrapers'];
      if (disabled is List) {
        for (final uid in disabled.whereType<String>()) {
          final key = hiveKey(uid);
          final row = _scrapers!.get(key);
          if (row == null) continue;
          await _scrapers!.put(key, {...row, 'userEnabled': false});
          changed = true;
        }
      }
      final settings = raw['settings'];
      if (settings is Map) {
        for (final entry in settings.entries) {
          final uid = entry.key;
          final values = entry.value;
          if (uid is! String || values is! Map) continue;
          final row = _scrapers!.get(hiveKey(uid));
          if (row == null) continue;
          final types = row['fieldTypes'] as Map? ?? const {};
          final portable = <String, dynamic>{
            for (final value in values.entries)
              if (value.key is String &&
                  types[value.key] != 'password' &&
                  _portableValue(value.value))
                value.key as String: value.value,
          };
          if (portable.isEmpty) continue;
          await _prefs!.put(_settingsKey(uid), {
            ...settingsOf(uid),
            ...portable,
          });
          changed = true;
        }
      }
      if (changed) _changed();
    });
  }
}
