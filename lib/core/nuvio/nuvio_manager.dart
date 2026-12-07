import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../hive/safe_box.dart';
import '../profiles/profile_scope.dart';
import '../profiles/profile_sources.dart';
import 'nuvio_models.dart';
import 'nuvio_script_store.dart';

/// Result returned when adding or refreshing a Nuvio plugin repository.
class NuvioRepoSyncResult {
  const NuvioRepoSyncResult({
    required this.repo,
    required this.scrapers,
    this.failedScrapers = const [],
  });

  final NuvioRepo repo;
  final List<NuvioScraper> scrapers;
  final List<String> failedScrapers;
}

/// Persists Nuvio plugin repositories, scraper metadata, downloaded `.js` files,
/// and global / per-scraper enablement state.
class NuvioManager extends ChangeNotifier {
  NuvioManager({
    Dio? dio,
    NuvioScriptStore? scriptStore,
    Box<Map>? reposBox,
    Box<Map>? scrapersBox,
    Box<dynamic>? prefsBox,
    ProfileSources? profiles,
  }) : _dio = dio ?? Dio(),
       _scriptStore = scriptStore ?? NuvioScriptStore(),
       _reposBox = reposBox,
       _scrapersBox = scrapersBox,
       _prefsBox = prefsBox,
       _profiles = profiles {
    _profiles?.revision.addListener(_onProfilesChanged);
  }

  static const String reposBoxName = 'nuvio_repos';
  static const String scrapersBoxName = 'nuvio_scrapers';
  static const String prefsBoxName = 'nuvio_prefs';
  static const String _globalEnabledKey = 'global_enabled';
  static const String _groupByRepoKey = 'group_by_repo';
  static const String _enableInStremioModeKey = 'enable_in_stremio_mode';
  static const String _maxConcurrentPluginsKey = 'max_concurrent_plugins';

  static const int minConcurrentPlugins = 1;
  static const int maxConcurrentPluginsLimit = 10;
  static const int defaultConcurrentPlugins = 3;

  final Dio _dio;
  final NuvioScriptStore _scriptStore;
  final ProfileSources? _profiles;
  Box<Map>? _reposBox;
  Box<Map>? _scrapersBox;
  Box<dynamic>? _prefsBox;

  bool _initialized = false;
  bool _globalEnabled = true;
  int _maxConcurrentPlugins = defaultConcurrentPlugins;
  final Map<String, bool> _groupByRepoByProfile = {};
  final Map<String, bool> _enableInStremioModeByProfile = {};
  int _revision = 0;

  final Map<String, NuvioRepo> _repos = {};
  final Map<String, NuvioScraper> _scrapers = {};

  bool get isInitialized => _initialized;
  bool get globalEnabled => _globalEnabled;
  int get maxConcurrentPlugins => _maxConcurrentPlugins;
  String get _activeProfileId => _profiles?.effective() ?? kDefaultProfileId;
  bool get groupByRepo => _groupByRepoByProfile[_activeProfileId] ?? true;
  bool get enableInStremioMode =>
      _enableInStremioModeByProfile[_activeProfileId] ?? false;
  int get revision => _revision;

  void _onProfilesChanged() {
    _bumpRevision();
  }

  @override
  void dispose() {
    _profiles?.revision.removeListener(_onProfilesChanged);
    super.dispose();
  }

  static String _scopedPrefKey(String baseKey, String profileId) =>
      profileId == kDefaultProfileId ? baseKey : '$baseKey:$profileId';

  List<NuvioRepo> get repos {
    final list = _repos.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(list);
  }

  List<NuvioScraper> get scrapers {
    final list = _scrapers.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return List.unmodifiable(list);
  }

  List<NuvioScraper> scrapersForRepo(String repoId) =>
      scrapers.where((s) => s.repoId == repoId).toList(growable: false);

  List<NuvioScraper> get enabledScrapers {
    if (!_globalEnabled) return const [];
    return scrapers.where((s) => s.enabled).toList(growable: false);
  }

  List<NuvioScraper> enabledScrapersFor(String mediaType) {
    if (!_globalEnabled) return const [];
    return scrapers
        .where((s) => s.enabled && s.supportsMediaType(mediaType))
        .toList(growable: false);
  }

  List<NuvioScraper> enabledScrapersForRepo(String repoId) {
    if (!_globalEnabled) return const [];
    return scrapers
        .where((s) => s.repoId == repoId && s.enabled)
        .toList(growable: false);
  }

  NuvioRepo? repoById(String repoId) => _repos[repoId];
  NuvioScraper? scraperByUid(String uid) => _scrapers[uid];

  Future<void> init() async {
    _reposBox ??= await openBoxSafely<Map>(reposBoxName);
    _scrapersBox ??= await openBoxSafely<Map>(scrapersBoxName);
    _prefsBox ??= await openBoxSafely<dynamic>(prefsBoxName);

    _repos.clear();
    for (final raw in _reposBox!.values) {
      final repo = NuvioRepo.fromMap(raw);
      if (repo != null) _repos[repo.id] = repo;
    }

    _scrapers.clear();
    for (final raw in _scrapersBox!.values) {
      final scraper = NuvioScraper.fromMap(raw);
      if (scraper != null) _scrapers[scraper.uid] = scraper;
    }

    final savedGlobal = _prefsBox!.get(_globalEnabledKey);
    _globalEnabled = savedGlobal is bool ? savedGlobal : true;
    _maxConcurrentPlugins = _clampConcurrency(
      _prefsBox!.get(_maxConcurrentPluginsKey),
    );
    _loadBoolPrefsMap(_groupByRepoKey, _groupByRepoByProfile);
    _loadBoolPrefsMap(_enableInStremioModeKey, _enableInStremioModeByProfile);
    _initialized = true;
    notifyListeners();
  }

  static int _clampConcurrency(Object? raw) {
    final n = raw is int
        ? raw
        : (raw is num ? raw.toInt() : defaultConcurrentPlugins);
    return n.clamp(minConcurrentPlugins, maxConcurrentPluginsLimit);
  }

  void _loadBoolPrefsMap(String baseKey, Map<String, bool> out) {
    out.clear();
    final def = _prefsBox!.get(baseKey);
    if (def is bool) out[kDefaultProfileId] = def;
    final prefix = '$baseKey:';
    for (final k in _prefsBox!.keys) {
      final ks = '$k';
      if (ks.startsWith(prefix)) {
        final v = _prefsBox!.get(k);
        if (v is bool) {
          out[ks.substring(prefix.length)] = v;
        }
      }
    }
  }

  Future<void> _ensureReady() async {
    if (!_initialized) await init();
  }

  void _bumpRevision() {
    _revision++;
    notifyListeners();
  }

  Future<void> setGlobalEnabled(bool enabled) async {
    await _ensureReady();
    if (_globalEnabled == enabled) return;
    _globalEnabled = enabled;
    await _prefsBox!.put(_globalEnabledKey, enabled);
    _bumpRevision();
  }

  Future<void> setGroupByRepo(bool enabled) async {
    await _ensureReady();
    final pid = _activeProfileId;
    final cur = _groupByRepoByProfile[pid] ?? true;
    if (cur == enabled) return;
    _groupByRepoByProfile[pid] = enabled;
    await _prefsBox!.put(_scopedPrefKey(_groupByRepoKey, pid), enabled);
    _bumpRevision();
  }

  Future<void> setMaxConcurrentPlugins(int count) async {
    await _ensureReady();
    final clamped = count.clamp(minConcurrentPlugins, maxConcurrentPluginsLimit);
    if (_maxConcurrentPlugins == clamped) return;
    _maxConcurrentPlugins = clamped;
    await _prefsBox!.put(_maxConcurrentPluginsKey, clamped);
    _bumpRevision();
  }

  Future<void> setEnableInStremioMode(bool enabled) async {
    await _ensureReady();
    final pid = _activeProfileId;
    final cur = _enableInStremioModeByProfile[pid] ?? false;
    if (cur == enabled) return;
    _enableInStremioModeByProfile[pid] = enabled;
    await _prefsBox!.put(_scopedPrefKey(_enableInStremioModeKey, pid), enabled);
    _bumpRevision();
  }

  Future<void> setScraperEnabled(String uid, bool enabled) async {
    await _ensureReady();
    final existing = _scrapers[uid];
    if (existing == null || existing.enabled == enabled) return;
    final updated = existing.copyWith(enabled: enabled);
    _scrapers[uid] = updated;
    await _scrapersBox!.put(uid, updated.toMap());
    _bumpRevision();
  }

  /// Fetches and installs a Nuvio repository from [manifestUrl].
  ///
  /// If a repository with the same normalized URL already exists, refreshes it
  /// in place while keeping existing per-scraper toggle states.
  Future<NuvioRepoSyncResult> addRepo(
    String manifestUrl, {
    CancelToken? cancelToken,
  }) async {
    await _ensureReady();
    final trimmedUrl = manifestUrl.trim();
    final existing = _repos.values
        .where(
          (r) => r.manifestUrl.trim().toLowerCase() == trimmedUrl.toLowerCase(),
        )
        .firstOrNull;
    if (existing != null) {
      return refreshRepo(existing.id, cancelToken: cancelToken);
    }

    final rawJson = await _fetchText(trimmedUrl, cancelToken: cancelToken);
    final parsed = NuvioManifestParser.parse(rawJson, manifestUrl: trimmedUrl);

    final downloadedUids = <String>[];
    final failedNames = <String>[];
    final installedScrapers = <NuvioScraper>[];

    await _downloadBatch(
      parsed.scrapers,
      cancelToken: cancelToken,
      onEach: (s, code, err) async {
        if (code != null) {
          await _scriptStore.writeScript(s.uid, code);
          downloadedUids.add(s.uid);
          installedScrapers.add(s);
        } else {
          failedNames.add(s.name);
        }
      },
    );

    if (installedScrapers.isEmpty) {
      await _scriptStore.deleteScripts(downloadedUids);
      throw const NuvioManifestException(
        'Failed to download any scraper script from repository',
      );
    }

    final repoToSave = failedNames.isEmpty
        ? parsed.repo
        : parsed.repo.copyWith(
            lastError: () =>
                'Failed to fetch ${failedNames.length} script(s): ${failedNames.join(', ')}',
          );

    _repos[repoToSave.id] = repoToSave;
    await _reposBox!.put(repoToSave.id, repoToSave.toMap());

    for (final s in installedScrapers) {
      _scrapers[s.uid] = s;
      await _scrapersBox!.put(s.uid, s.toMap());
    }

    _bumpRevision();
    return NuvioRepoSyncResult(
      repo: repoToSave,
      scrapers: installedScrapers,
      failedScrapers: failedNames,
    );
  }

  /// Re-fetches `manifest.json` and updates scripts for [repoId], preserving
  /// existing per-scraper enabled toggles and cleaning up removed scrapers.
  Future<NuvioRepoSyncResult> refreshRepo(
    String repoId, {
    CancelToken? cancelToken,
  }) async {
    await _ensureReady();
    final current = _repos[repoId];
    if (current == null) {
      throw NuvioManifestException('Repository not found: $repoId');
    }

    final String rawJson;
    final ParsedNuvioManifest parsed;
    try {
      rawJson = await _fetchText(current.manifestUrl, cancelToken: cancelToken);
      parsed = NuvioManifestParser.parse(
        rawJson,
        manifestUrl: current.manifestUrl,
        repoIdOverride: current.id,
      );
    } catch (e) {
      final errored = current.copyWith(lastError: () => e.toString());
      _repos[repoId] = errored;
      await _reposBox!.put(repoId, errored.toMap());
      _bumpRevision();
      rethrow;
    }

    final oldScrapers = _scrapers.values
        .where((s) => s.repoId == repoId)
        .toList();
    final previousEnabled = <String, bool>{
      for (final s in oldScrapers) s.uid: s.enabled,
    };

    final nextScrapers = <NuvioScraper>[];
    final failedNames = <String>[];

    await _downloadBatch(
      parsed.scrapers,
      cancelToken: cancelToken,
      onEach: (s, code, err) async {
        final keptEnabled = previousEnabled[s.uid] ?? s.enabled;
        final normalized = s.copyWith(enabled: keptEnabled);
        if (code != null) {
          await _scriptStore.writeScript(normalized.uid, code);
          nextScrapers.add(normalized);
        } else {
          // Keep existing cached copy if a previously installed scraper temporarily
          // fails to download during refresh.
          if (await _scriptStore.hasScript(normalized.uid)) {
            nextScrapers.add(normalized);
          }
          failedNames.add(normalized.name);
        }
      },
    );

    if (nextScrapers.isEmpty) {
      final errored = current.copyWith(
        lastError: () => 'Failed to download scripts from repository',
      );
      _repos[repoId] = errored;
      await _reposBox!.put(repoId, errored.toMap());
      _bumpRevision();
      throw const NuvioManifestException(
        'Failed to download any scraper script during refresh',
      );
    }

    final nextUids = nextScrapers.map((s) => s.uid).toSet();
    final removedUids = <String>[];
    for (final old in oldScrapers) {
      if (!nextUids.contains(old.uid)) {
        removedUids.add(old.uid);
        _scrapers.remove(old.uid);
        await _scrapersBox!.delete(old.uid);
      }
    }
    if (removedUids.isNotEmpty) {
      await _scriptStore.deleteScripts(removedUids);
    }

    for (final s in nextScrapers) {
      _scrapers[s.uid] = s;
      await _scrapersBox!.put(s.uid, s.toMap());
    }

    final savedRepo = parsed.repo.copyWith(
      lastError: () => failedNames.isEmpty
          ? null
          : 'Partial refresh failure: ${failedNames.join(', ')}',
    );
    final updatedRepo = NuvioRepo(
      id: savedRepo.id,
      name: savedRepo.name,
      manifestUrl: savedRepo.manifestUrl,
      description: savedRepo.description,
      version: savedRepo.version,
      author: savedRepo.author,
      addedAtMs: current.addedAtMs,
      updatedAtMs: savedRepo.updatedAtMs,
      lastError: savedRepo.lastError,
    );
    _repos[repoId] = updatedRepo;
    await _reposBox!.put(repoId, updatedRepo.toMap());
    _bumpRevision();

    return NuvioRepoSyncResult(
      repo: updatedRepo,
      scrapers: nextScrapers,
      failedScrapers: failedNames,
    );
  }

  /// Deletes [repoId], all of its scraper metadata, and its cached `.js` files.
  Future<void> removeRepo(String repoId) async {
    await _ensureReady();
    final uids = _scrapers.values
        .where((s) => s.repoId == repoId)
        .map((s) => s.uid)
        .toList();

    for (final uid in uids) {
      _scrapers.remove(uid);
      await _scrapersBox!.delete(uid);
    }
    _repos.remove(repoId);
    await _reposBox!.delete(repoId);
    await _scriptStore.deleteScripts(uids);
    _bumpRevision();
  }

  /// Reads cached `.js` code for [scraper], falling back to network download if
  /// missing on disk (e.g. after restoring a profile or backup).
  Future<String?> loadScript(
    NuvioScraper scraper, {
    CancelToken? cancelToken,
  }) async {
    final cached = await _scriptStore.readScript(scraper.uid);
    if (cached != null && cached.isNotEmpty) return cached;
    try {
      final fetched = await _fetchText(
        scraper.scriptUrl,
        cancelToken: cancelToken,
      );
      if (fetched.isNotEmpty) {
        await _scriptStore.writeScript(scraper.uid, fetched);
        return fetched;
      }
    } catch (_) {}
    return null;
  }

  /// Downloads a standalone single-file `.js` script for the In-App Tester.
  Future<String> downloadScriptFromUrl(
    String scriptUrl, {
    CancelToken? cancelToken,
  }) => _fetchText(scriptUrl.trim(), cancelToken: cancelToken);

  /// Exports light metadata snapshot for [SourcesBackup] & [ProfileSources].
  Map<String, dynamic> exportBackupState() => <String, dynamic>{
    'globalEnabled': _globalEnabled,
    'maxConcurrentPlugins': _maxConcurrentPlugins,
    'groupByRepo': _groupByRepoByProfile[kDefaultProfileId] ?? true,
    'enableInStremioMode':
        _enableInStremioModeByProfile[kDefaultProfileId] ?? false,
    if (_groupByRepoByProfile.isNotEmpty)
      'profileGroupByRepo': Map<String, bool>.from(_groupByRepoByProfile),
    if (_enableInStremioModeByProfile.isNotEmpty)
      'profileEnableInStremioMode': Map<String, bool>.from(
        _enableInStremioModeByProfile,
      ),
    'repos': _repos.values.map((r) => r.toMap()).toList(),
    'scrapers': _scrapers.values.map((s) => s.toMap()).toList(),
  };

  /// Restores light metadata snapshot without erasing unaffected repos if merging,
  /// or replaces full state when switching profiles ([replaceExisting] = true).
  Future<void> restoreBackupState(
    Map<String, dynamic>? raw, {
    bool replaceExisting = false,
  }) async {
    await _ensureReady();
    if (raw == null) {
      if (replaceExisting) {
        final allUids = _scrapers.keys.toList();
        _repos.clear();
        _scrapers.clear();
        _groupByRepoByProfile.clear();
        _enableInStremioModeByProfile.clear();
        await _reposBox!.clear();
        await _scrapersBox!.clear();
        await _prefsBox!.clear();
        await _scriptStore.deleteScripts(allUids);
        _globalEnabled = true;
        _maxConcurrentPlugins = defaultConcurrentPlugins;
        await _prefsBox!.put(_globalEnabledKey, true);
        await _prefsBox!.put(_maxConcurrentPluginsKey, _maxConcurrentPlugins);
        _bumpRevision();
      }
      return;
    }

    if (replaceExisting) {
      final allUids = _scrapers.keys.toList();
      _repos.clear();
      _scrapers.clear();
      _groupByRepoByProfile.clear();
      _enableInStremioModeByProfile.clear();
      await _reposBox!.clear();
      await _scrapersBox!.clear();
      await _prefsBox!.clear();
      await _scriptStore.deleteScripts(allUids);
      _maxConcurrentPlugins = defaultConcurrentPlugins;
    }

    final g = raw['globalEnabled'];
    if (g is bool) {
      _globalEnabled = g;
      await _prefsBox!.put(_globalEnabledKey, g);
    }

    final maxConc = raw['maxConcurrentPlugins'];
    if (maxConc is num) {
      _maxConcurrentPlugins = _clampConcurrency(maxConc);
      await _prefsBox!.put(_maxConcurrentPluginsKey, _maxConcurrentPlugins);
    }

    final gbr = raw['groupByRepo'];
    if (gbr is bool) {
      _groupByRepoByProfile[kDefaultProfileId] = gbr;
      await _prefsBox!.put(_groupByRepoKey, gbr);
    }

    final stremio = raw['enableInStremioMode'];
    if (stremio is bool) {
      _enableInStremioModeByProfile[kDefaultProfileId] = stremio;
      await _prefsBox!.put(_enableInStremioModeKey, stremio);
    }

    await _restoreBoolPrefsMap(
      raw['profileGroupByRepo'],
      _groupByRepoKey,
      _groupByRepoByProfile,
    );
    await _restoreBoolPrefsMap(
      raw['profileEnableInStremioMode'],
      _enableInStremioModeKey,
      _enableInStremioModeByProfile,
    );

    final rawRepos = raw['repos'];
    if (rawRepos is List) {
      for (final r in rawRepos) {
        final repo = NuvioRepo.fromMap(r);
        if (repo != null) {
          _repos[repo.id] = repo;
          await _reposBox!.put(repo.id, repo.toMap());
        }
      }
    }

    final rawScrapers = raw['scrapers'];
    if (rawScrapers is List) {
      for (final s in rawScrapers) {
        final scraper = NuvioScraper.fromMap(s);
        if (scraper != null) {
          _scrapers[scraper.uid] = scraper;
          await _scrapersBox!.put(scraper.uid, scraper.toMap());
        }
      }
    }

    _bumpRevision();
  }

  Future<void> _restoreBoolPrefsMap(
    Object? rawMap,
    String baseKey,
    Map<String, bool> out,
  ) async {
    if (rawMap is! Map) return;
    for (final entry in rawMap.entries) {
      final pid = entry.key?.toString() ?? '';
      final val = entry.value;
      if (pid.isEmpty || val is! bool) continue;
      out[pid] = val;
      await _prefsBox!.put(_scopedPrefKey(baseKey, pid), val);
    }
  }

  Future<String> _fetchText(String url, {CancelToken? cancelToken}) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasScheme ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      throw NuvioManifestException('Invalid URL: $url');
    }
    final resp = await _dio.get<String>(
      url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        receiveTimeout: const Duration(seconds: 20),
        sendTimeout: const Duration(seconds: 15),
        validateStatus: (status) =>
            status != null && status >= 200 && status < 300,
      ),
    );
    final body = resp.data;
    if (body == null || body.trim().isEmpty) {
      throw NuvioManifestException('Empty response from $url');
    }
    return body;
  }

  Future<void> _downloadBatch(
    List<NuvioScraper> scrapers, {
    CancelToken? cancelToken,
    required Future<void> Function(NuvioScraper s, String? code, Object? error)
    onEach,
  }) async {
    const maxConcurrency = 4;
    var index = 0;

    Future<void> worker() async {
      while (index < scrapers.length) {
        if (cancelToken?.isCancelled ?? false) return;
        final current = scrapers[index++];
        try {
          final code = await _fetchText(
            current.scriptUrl,
            cancelToken: cancelToken,
          );
          await onEach(current, code, null);
        } catch (e) {
          await onEach(current, null, e);
        }
      }
    }

    final workers = List.generate(
      scrapers.length < maxConcurrency ? scrapers.length : maxConcurrency,
      (_) => worker(),
    );
    await Future.wait(workers);
  }
}
