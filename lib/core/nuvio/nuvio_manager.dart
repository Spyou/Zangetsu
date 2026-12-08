import 'dart:async';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../hive/safe_box.dart';
import '../logging/app_logger.dart';
import '../playback/pinned_sources.dart';
import '../profiles/profile_scope.dart';
import '../profiles/profile_sources.dart';
import '../zmode/match_store.dart';
import '../zmode/zmode_source_prefs.dart';
import 'nuvio_models.dart';
import 'nuvio_runtime.dart';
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
    NuvioRuntime Function()? runtimeFactory,
  }) : _dio = dio ?? Dio(),
       _scriptStore = scriptStore ?? NuvioScriptStore(),
       _reposBox = reposBox,
       _scrapersBox = scrapersBox,
       _prefsBox = prefsBox,
       _profiles = profiles,
       _runtimeFactory = runtimeFactory {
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
  final NuvioRuntime Function()? _runtimeFactory;
  final _settingsLoads =
      Map<NuvioScraper, Future<List<NuvioSetting>>>.identity();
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
  final Map<String, CancelToken> _activeSyncTokens = {};
  final Map<CancelToken, Completer<void>> _syncDone = {};
  final Map<String, Future<void>> _removals = {};
  final Map<String, Future<void>> _cacheWrites = {};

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

  static Future<ParsedNuvioManifest> _parseManifestAsync(
    String rawJson,
    String manifestUrl, [
    String? repoIdOverride,
  ]) => Isolate.run(
    () => _parseManifestOnIsolate((rawJson, manifestUrl, repoIdOverride)),
  );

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
    AppLogger.instance.log('[nuvio] addRepo start url=$trimmedUrl');
    final existing = _repos.values
        .where(
          (r) => r.manifestUrl.trim().toLowerCase() == trimmedUrl.toLowerCase(),
        )
        .firstOrNull;
    if (existing != null) {
      return refreshRepo(existing.id, cancelToken: cancelToken);
    }

    final syncToken = CancelToken();
    cancelToken?.whenCancel.then((_) {
      if (!syncToken.isCancelled) syncToken.cancel('caller_cancelled');
    });
    final urlKey = trimmedUrl.toLowerCase();
    if ((cancelToken?.isCancelled ?? false) ||
        _activeSyncTokens.containsKey(urlKey)) {
      syncToken.cancel('sync_unavailable');
    }
    _checkSyncCancellation(syncToken);
    _activeSyncTokens[urlKey] = syncToken;
    final done = _syncDone[syncToken] = Completer<void>();

    try {
      final rawJson = await _fetchText(trimmedUrl, cancelToken: syncToken);
      final parsed = rawJson.length > 16384
          ? await _parseManifestAsync(rawJson, trimmedUrl)
          : NuvioManifestParser.parse(rawJson, manifestUrl: trimmedUrl);
      if (_removals.containsKey(parsed.repo.id)) syncToken.cancel('repo_removed');
      _checkSyncCancellation(syncToken);
      _activeSyncTokens[parsed.repo.id] = syncToken;

      final downloadedUids = <String>[];
      final failedNames = <String>[];
      final installedScrapers = <NuvioScraper>[];

      await _downloadBatch(
        parsed.scrapers,
        cancelToken: syncToken,
        onEach: (s, code, err) async {
          if (code != null) {
            await _scriptStore.writeScript(s.uid, code);
            downloadedUids.add(s.uid);
            installedScrapers.add(s);
          } else {
            failedNames.add(s.name);
            AppLogger.instance.log(
              '[nuvio] addRepo script failed name=${s.name} err=$err',
              level: 'W',
            );
          }
        },
      );

      if (syncToken.isCancelled) {
        await _scriptStore.deleteScripts(downloadedUids);
        _checkSyncCancellation(syncToken);
      }
      if (installedScrapers.isEmpty) {
        await _scriptStore.deleteScripts(downloadedUids);
        AppLogger.instance.log(
          '[nuvio] addRepo failed: 0/${parsed.scrapers.length} scripts downloaded for $trimmedUrl',
          level: 'E',
        );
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

      final batchScrapers = <String, Map>{};
      for (final s in installedScrapers) {
        _scrapers[s.uid] = s;
        batchScrapers[s.uid] = s.toMap();
      }
      await _scrapersBox!.putAll(batchScrapers);

      _bumpRevision();
      AppLogger.instance.log(
        '[nuvio] addRepo done repo=${repoToSave.id} installed=${installedScrapers.length} failed=${failedNames.length}',
      );
      return NuvioRepoSyncResult(
        repo: repoToSave,
        scrapers: installedScrapers,
        failedScrapers: failedNames,
      );
    } catch (e) {
      AppLogger.instance.log('[nuvio] addRepo error url=$trimmedUrl: $e', level: 'E');
      rethrow;
    } finally {
      _activeSyncTokens.removeWhere((_, v) => identical(v, syncToken));
      _syncDone.remove(syncToken);
      done.complete();
    }
  }

  /// Re-fetches `manifest.json` and updates scripts for [repoId], preserving
  /// existing per-scraper enabled toggles and cleaning up removed scrapers.
  Future<NuvioRepoSyncResult> refreshRepo(
    String repoId, {
    CancelToken? cancelToken,
  }) async {
    await _ensureReady();
    final syncToken = CancelToken();
    if ((cancelToken?.isCancelled ?? false) ||
        _removals.containsKey(repoId) ||
        _activeSyncTokens.containsKey(repoId)) {
      syncToken.cancel('sync_unavailable');
    }
    _checkSyncCancellation(syncToken);
    if (cancelToken != null) {
      unawaited(cancelToken.whenCancel.then((_) {
        if (!syncToken.isCancelled) syncToken.cancel('caller_cancelled');
      }));
    }
    _activeSyncTokens[repoId] = syncToken;
    final done = _syncDone[syncToken] = Completer<void>();
    try {
      return await _refreshRepo(repoId, syncToken);
    } finally {
      _activeSyncTokens.remove(repoId);
      _syncDone.remove(syncToken);
      done.complete();
    }
  }

  void _checkSyncCancellation(CancelToken token) {
    final error = token.cancelError;
    if (error != null) throw error;
  }

  Future<NuvioRepoSyncResult> _refreshRepo(
    String repoId,
    CancelToken cancelToken,
  ) async {
    final current = _repos[repoId];
    if (current == null) {
      throw NuvioManifestException('Repository not found: $repoId');
    }

    final String rawJson;
    final ParsedNuvioManifest parsed;
    try {
      rawJson = await _fetchText(current.manifestUrl, cancelToken: cancelToken);
      parsed = rawJson.length > 16384
          ? await _parseManifestAsync(rawJson, current.manifestUrl, current.id)
          : NuvioManifestParser.parse(
              rawJson,
              manifestUrl: current.manifestUrl,
              repoIdOverride: current.id,
            );
    } catch (e) {
      _checkSyncCancellation(cancelToken);
      final errored = current.copyWith(lastError: () => e.toString());
      _repos[repoId] = errored;
      await _reposBox!.put(repoId, errored.toMap());
      _bumpRevision();
      rethrow;
    }

    final oldScrapers = _scrapers.values
        .where((s) => s.repoId == repoId)
        .toList();
    final previousScrapers = <String, NuvioScraper>{
      for (final s in oldScrapers) s.uid: s,
    };

    final nextScrapers = <NuvioScraper>[];
    final failedNames = <String>[];

    await _downloadBatch(
      parsed.scrapers,
      cancelToken: cancelToken,
      onEach: (s, code, err) async {
        final previous = previousScrapers[s.uid];
        final needsSchema = s.hasSettings && s.settings.isEmpty;
        final normalized = s.copyWith(
          enabled: previous?.enabled,
          settings: needsSchema ? previous?.settings ?? const [] : s.settings,
          settingsResolved: !needsSchema && s.settingsResolved,
        );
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

    if (cancelToken.isCancelled) {
      await _scriptStore.deleteScripts(
        nextScrapers.where((s) => !previousScrapers.containsKey(s.uid)).map((s) => s.uid),
      );
      _checkSyncCancellation(cancelToken);
    }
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
      }
    }
    if (removedUids.isNotEmpty) {
      await _scrapersBox!.deleteAll(removedUids);
      await _scriptStore.deleteScripts(removedUids);
    }

    for (final s in nextScrapers) {
      _scrapers[s.uid] = s;
    }
    await _scrapersBox!.putAll({
      for (final s in nextScrapers) s.uid: s.toMap(),
    });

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
    final running = _removals[repoId];
    if (running != null) return running;
    final removal = _removeRepo(repoId);
    _removals[repoId] = removal;
    try {
      await removal;
    } finally {
      _removals.remove(repoId);
    }
  }

  Future<void> _removeRepo(String repoId) async {
    final repo = _repos[repoId];
    final tokens = {
      _activeSyncTokens[repoId],
      if (repo != null) _activeSyncTokens[repo.manifestUrl.trim().toLowerCase()],
    }.whereType<CancelToken>();
    for (final token in tokens) {
      if (!token.isCancelled) token.cancel('repo_removed');
      await _syncDone[token]?.future;
    }

    final uids = _scrapers.values
        .where((s) => s.repoId == repoId)
        .map((s) => s.uid)
        .toList();

    if (uids.isNotEmpty) await _scrapersBox!.deleteAll(uids);
    await _reposBox!.delete(repoId);
    await _prefsBox!.deleteAll([
      for (final key in _prefsBox!.keys.whereType<String>())
        if (key.startsWith('$_settingsPrefix$repoId:') ||
            uids.any((uid) => key == '$_settingsPrefix$uid')) key,
    ]);
    for (final uid in uids) {
      _scrapers.remove(uid);
    }
    _repos.remove(repoId);
    _bumpRevision();

    // A cache write that was already issued can finish after cancellation.
    // Wait for it before deleting the files and allowing a re-install.
    await Future.wait([
      for (final uid in uids) ?_cacheWrites[uid],
    ]);
    await _scriptStore.deleteScripts(uids);

    final scraperIds = {for (final uid in uids) 'nuvio:$uid'};
    bool belongsToRepo(String id) =>
        id == 'nuvio_repo:$repoId' ||
        scraperIds.contains(id) ||
        id.startsWith('nuvio:$repoId:');
    await PinnedSources.removeMatching(belongsToRepo);
    if (Hive.isBoxOpen(MatchStore.boxName) ||
        await Hive.boxExists(MatchStore.boxName)) {
      await (await MatchStore.open()).removeSources(belongsToRepo);
    }
    if (Hive.isBoxOpen(ZSourcePrefs.boxName) ||
        await Hive.boxExists(ZSourcePrefs.boxName)) {
      await (await ZSourcePrefs.open()).removeSources(belongsToRepo);
    }
    final profiles = _profiles;
    if (profiles != null) {
      await profiles.dropKey(ProfileSources.nsNuvioRepo, repoId);
      await profiles.dropMatchingKeys(
        ProfileSources.nsNuvio,
        (id) => belongsToRepo(id) || belongsToRepo('nuvio:$id'),
      );
    }
    AppLogger.instance.log(
      '[nuvio] removeRepo id=$repoId scrapers=${uids.length}',
    );
  }

  /// Reads cached `.js` code for [scraper], falling back to network download if
  /// missing on disk (e.g. after restoring a profile or backup).
  Future<String?> loadScript(
    NuvioScraper scraper, {
    CancelToken? cancelToken,
  }) async {
    bool unavailable() =>
        (cancelToken?.isCancelled ?? false) ||
        _removals.containsKey(scraper.repoId) ||
        !_scrapers.containsKey(scraper.uid);
    if (unavailable()) return null;
    try {
      final cached = await _scriptStore.readScript(scraper.uid);
      if (unavailable()) return null;
      if (cached != null && cached.isNotEmpty) return cached;
      final fetched = await _fetchText(
        scraper.scriptUrl,
        cancelToken: cancelToken,
      );
      if (fetched.isNotEmpty && !unavailable()) {
        final write = _cacheWrites[scraper.uid] ??= _scriptStore
            .writeScript(scraper.uid, fetched)
            .catchError((Object _) {});
        try {
          await write;
        } finally {
          if (identical(_cacheWrites[scraper.uid], write)) {
            _cacheWrites.remove(scraper.uid);
          }
        }
        if (!unavailable()) return fetched;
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
  static const _settingsPrefix = 'scraperSettings:';

  Future<List<NuvioSetting>> resolveSettings(NuvioScraper scraper) async {
    await _ensureReady();
    final current = _scrapers[scraper.uid];
    if (current == null || _removals.containsKey(scraper.repoId)) {
      throw StateError('Scraper is no longer installed');
    }
    if (!current.hasSettings || current.settingsResolved) {
      return current.settings;
    }
    final load = _settingsLoads.putIfAbsent(current, () async {
      final runtime = _runtimeFactory?.call() ?? NuvioRuntime(dio: _dio);
      try {
        final settings = await runtime.loadScraperSettings(
          current,
          loadScript: (token) => loadScript(current, cancelToken: token),
        );
        if (!identical(_scrapers[current.uid], current) ||
            _removals.containsKey(current.repoId)) {
          throw StateError('Scraper changed while loading settings');
        }
        final updated = current.copyWith(
          settings: settings,
          settingsResolved: true,
        );
        final write = _scrapersBox!.put(updated.uid, updated.toMap());
        _scrapers[updated.uid] = updated;
        try {
          await write;
        } catch (_) {
          if (identical(_scrapers[current.uid], updated)) {
            _scrapers[current.uid] = current;
          }
          rethrow;
        }
        notifyListeners();
        return settings;
      } finally {
        if (_runtimeFactory == null) runtime.dispose();
      }
    });
    try {
      return await load;
    } finally {
      if (identical(_settingsLoads[current], load)) {
        _settingsLoads.remove(current);
      }
    }
  }

  Map<String, dynamic> scraperConfig(NuvioScraper scraper) {
    final current = _scrapers[scraper.uid] ?? scraper;
    final saved = _prefsBox?.get('$_settingsPrefix${scraper.uid}');
    if (current.settings.isEmpty && current.hasSettings && saved is Map) {
      return Map<String, dynamic>.from(saved);
    }
    return {
      for (final field in current.settings)
        field.key: ?(field.normalize(saved is Map ? saved[field.key] : null) ??
            field.defaultValue),
    };
  }

  Future<void> setScraperConfig(String uid, Map<String, dynamic> values) async {
    await _ensureReady();
    final scraper = _scrapers[uid];
    if (scraper == null || _removals.containsKey(scraper.repoId)) return;
    final overrides = <String, dynamic>{
      if (scraper.hasSettings && scraper.settings.isEmpty)
        for (final entry in values.entries)
          if (entry.key.isNotEmpty && entry.key != '__proto__')
            if (entry.value case String() || bool() || num(isFinite: true))
              entry.key: entry.value,
      for (final field in scraper.settings)
        if (field.normalize(values[field.key]) case final value?)
          if (value != field.defaultValue) field.key: value,
    };
    final key = '$_settingsPrefix$uid';
    if (overrides.isEmpty) {
      await _prefsBox!.delete(key);
    } else {
      await _prefsBox!.put(key, overrides);
    }
  }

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
    'scraperSettings': {
      for (final uid in _scrapers.keys)
        if (_prefsBox?.get('$_settingsPrefix$uid') case final Map values)
          uid: Map<String, dynamic>.from(values),
    },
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

    final rawSettings = raw['scraperSettings'];
    if (rawSettings is Map) {
      for (final entry in rawSettings.entries) {
        if (entry.key is String && entry.value is Map) {
          await setScraperConfig(entry.key as String, {
            for (final value in (entry.value as Map).entries)
              if (value.key is String) value.key as String: value.value,
          });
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
          if (cancelToken?.isCancelled ?? false) return;
          await onEach(current, code, null);
        } catch (e) {
          if (cancelToken?.isCancelled ?? false) return;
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

ParsedNuvioManifest _parseManifestOnIsolate((String, String, String?) args) =>
    NuvioManifestParser.parse(
      args.$1,
      manifestUrl: args.$2,
      repoIdOverride: args.$3,
    );
