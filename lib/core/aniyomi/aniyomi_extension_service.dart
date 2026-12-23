import 'dart:async';
import '../profiles/profile_sources.dart';
import '../ui/global_messenger.dart';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';

import '../models/source_pref.dart';
import '../provider/provider_manager.dart' show AniyomiManager;
import 'aniyomi_provider.dart';
import '../hive/source_origin_store.dart';
import 'aniyomi_repo.dart';
import 'aniyomi_source_info.dart';
import 'aniyomi_update.dart';

export 'aniyomi_source_info.dart';

/// Dart-side wrapper around the `zangetsu/aniyomi` [MethodChannel].
///
/// Mirrors the three methods exposed by `AniyomiBridge.attach()` on the
/// Android side. All methods are thin channel invocations; no caching or
/// business logic lives here.
class AniyomiExtensionService {
  static const MethodChannel _channel = MethodChannel('zangetsu/aniyomi');

  /// Hive box name used to persist installed pkg → apk-path entries so they
  /// can be reloaded on a cold start without re-downloading.
  static const String installedBoxName = 'aniyomi_installed';

  /// Loads and registers a single extension APK located at [apkPath].
  ///
  /// Throws a [PlatformException] with code `"LOAD"` when the APK is not a
  /// valid Aniyomi anime extension or the lib version is out of range.
  Future<void> installExtension(String apkPath) async {
    await _channel.invokeMethod<void>('installExtension', {'apkPath': apkPath});
  }

  /// Loads every `*.apk` found in [dir] and registers them.
  Future<void> loadInstalled(String dir) async {
    await _channel.invokeMethod<void>('loadInstalled', {'dir': dir});
  }

  /// Returns all currently registered sources as a list of [AniyomiSourceInfo].
  ///
  /// The native bridge serialises the list as a JSON string; this method
  /// deserialises it. Returns an empty list on any decoding failure.
  Future<List<AniyomiSourceInfo>> listSources() async {
    final raw = await _channel.invokeMethod<String>('listSources');
    if (raw == null || raw.isEmpty) return [];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => AniyomiSourceInfo.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return [];
    }
  }

  /// Returns the source's filter-list schema JSON (see [AniyomiFilters]), or
  /// null when the source has no filters or any channel error occurs.
  Future<String?> getFilterList(int sourceId) async {
    try {
      return await _channel.invokeMethod<String>(
        'getFilterList',
        {'sourceId': sourceId},
      );
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// Returns true when the native source with [sourceId] implements
  /// ConfigurableAnimeSource and has settings to show.
  ///
  /// Returns false on any channel error (source not found, not configurable).
  Future<bool> hasSourceSettings(int sourceId) async {
    try {
      final result = await _channel.invokeMethod<bool>(
        'hasSourceSettings',
        {'sourceId': sourceId},
      );
      return result ?? false;
    } on PlatformException {
      return false;
    }
  }

  /// Launches the native AniyomiSettingsActivity for the source with [sourceId].
  ///
  /// No-op (returns without error) when the source has no settings.
  Future<void> openSourceSettings(int sourceId) async {
    try {
      await _channel.invokeMethod<void>('openSourceSettings', {'sourceId': sourceId});
    } on PlatformException catch (e) {
      debugPrint('[aniyomi] openSourceSettings($sourceId) failed: $e');
    }
  }

  /// The source's own settings as data, so the app can draw them itself.
  ///
  /// Empty when the source has none. Never throws: a source that blows up while
  /// declaring its settings returns null, and the caller falls back to the
  /// native screen ([openSourceSettings]) rather than showing an empty page for
  /// a source that does have settings.
  Future<List<SourcePref>?> readSourceSettings(int sourceId) async {
    try {
      final raw = await _channel.invokeMethod<List<Object?>>(
        'readSourceSettings',
        {'sourceId': sourceId},
      );
      return SourcePref.listFrom(raw);
    } catch (e) {
      debugPrint('[aniyomi] readSourceSettings($sourceId) failed: $e');
      return null;
    }
  }

  /// Apply one setting. False when the source refused it or the key is gone.
  ///
  /// The write runs through the source's own change listener on the native
  /// side, so a source that reacts to a setting — a domain switcher, a language
  /// toggle — reacts exactly as it would on its own screen.
  Future<bool> writeSourceSetting(
    int sourceId,
    String key,
    Object? value,
  ) async {
    try {
      final ok = await _channel.invokeMethod<bool>('writeSourceSetting', {
        'sourceId': sourceId,
        'key': key,
        'value': value,
      });
      return ok ?? false;
    } catch (e) {
      debugPrint('[aniyomi] writeSourceSetting($key) failed: $e');
      return false;
    }
  }

  /// Downloads the extension APK from [entry.apkUrl], installs it, then
  /// builds an [AniyomiProvider] for every new source in the package.
  ///
  /// Steps:
  /// 1. Download the APK to `<app-support>/aniyomi/<pkg>.apk` (or
  ///    [apkDirectory] when supplied, which is useful in tests).
  /// 2. Call [installExtension] over the native channel.
  /// 3. Call [listSources] and filter to sources whose [AniyomiSourceInfo.pkg]
  ///    matches [entry.pkg].
  /// 4. Persist `pkg → apk path` in the `'aniyomi_installed'` Hive box so
  ///    [loadInstalled] can restore providers on the next cold start.
  /// 5. Register each new provider in the optional [manager] (falls back to
  ///    `GetIt.instance<AniyomiManager>()` when the type is registered there).
  ///
  /// Never throws — returns `[]` on any failure and logs the error.
  ///
  /// [downloader] lets callers (and tests) substitute the download step without
  /// a real network connection. When omitted the method calls `sl<Dio>().download`.
  Future<List<AniyomiProvider>> installFromRepo(
    AniyomiRepoEntry entry, {
    Dio? dio,
    Directory? apkDirectory,
    Future<void> Function(String url, String savePath)? downloader,
    AniyomiManager? manager,

    /// Add it to the active profile's list. Updates of an extension someone
    /// already has pass false, so they can't hand it to the wrong profile.
    bool claim = true,
  }) async {
    // One at a time per extension: they share a file, and every source of an
    // extension has its own Update button.
    for (
      var running = _installing[entry.pkg];
      running != null;
      running = _installing[entry.pkg]
    ) {
      final done = await running;
      if (!claim) return done;
    }
    final install = _install(
      entry,
      dio: dio,
      apkDirectory: apkDirectory,
      downloader: downloader,
      manager: manager,
      claim: claim,
    );
    _installing[entry.pkg] = install;
    try {
      return await install;
    } finally {
      unawaited(_installing.remove(entry.pkg));
    }
  }

  static final _installing = <String, Future<List<AniyomiProvider>>>{};

  Future<List<AniyomiProvider>> _install(
    AniyomiRepoEntry entry, {
    required Dio? dio,
    required Directory? apkDirectory,
    required Future<void> Function(String url, String savePath)? downloader,
    required AniyomiManager? manager,
    required bool claim,
  }) async {
    // The installed APK, set aside while a new one takes its place.
    File? old;
    var apkPath = '';
    try {
      // Profiles: the APK is installed once for the whole device.
      final owners = GetIt.instance.isRegistered<ProfileSources>()
          ? GetIt.instance.get<ProfileSources>()
          : null;
      final deviceHas =
          Hive.isBoxOpen(installedBoxName) &&
          Hive.box<dynamic>(installedBoxName).containsKey(entry.pkg);
      if (claim && owners != null) {
        if (owners.isLocked) {
          showGlobalSnack("This profile uses the main profile's sources.");
          return [];
        }
        final mgr =
            manager ??
            (GetIt.instance.isRegistered<AniyomiManager>()
                ? GetIt.instance.get<AniyomiManager>()
                : null);
        if (deviceHas &&
            mgr != null &&
            !owners.isVisible(ProfileSources.nsAni, entry.pkg)) {
          // Already on the device for another profile: turning it on here needs
          // no download.
          await owners.addOwner(
            ProfileSources.nsAni,
            entry.pkg,
            alreadyOnDevice: true,
          );
          return mgr.allInstalled
              .whereType<AniyomiProvider>()
              .where((p) => p.info.pkg == entry.pkg)
              .toList();
        }
      }
      // 1. Resolve the APK save directory.
      final Directory apkDir;
      if (apkDirectory != null) {
        apkDir = apkDirectory;
      } else {
        final support = await getApplicationSupportDirectory();
        apkDir = Directory('${support.path}/aniyomi');
      }
      await apkDir.create(recursive: true);
      apkPath = '${apkDir.path}/${entry.pkg}.apk';

      // 2. Download the APK beside the installed one, so a download that fails
      // leaves that one alone.
      final part = File('$apkPath.part');
      try {
        if (downloader != null) {
          await downloader(entry.apkUrl, part.path);
        } else {
          final effectiveDio = dio ?? GetIt.instance.get<Dio>();
          await _downloadApk(effectiveDio, entry.apkUrl, part.path);
        }
        final installed = File(apkPath);
        if (await installed.exists()) {
          if (deviceHas) {
            old = await installed.rename('$apkPath.old');
          } else {
            // Left over from an uninstall: nothing to go back to.
            await installed.delete();
          }
        }
        await part.rename(apkPath);
      } finally {
        if (await part.exists()) await part.delete();
      }

      // 3. Install and list sources.
      await installExtension(apkPath);
      final allSources = await listSources();
      final providers = allSources
          .where((s) => s.pkg == entry.pkg)
          .map((s) => AniyomiProvider(info: s))
          .toList();
      if (providers.isEmpty && old != null) {
        throw StateError('the new version has no sources');
      }

      // 4. Persist pkg → apk path so loadInstalled can restore on next boot.
      if (Hive.isBoxOpen(installedBoxName)) {
        await Hive.box<dynamic>(installedBoxName).put(entry.pkg, apkPath);
      }
      SourceOriginStore.record(
        entry.pkg,
        AniyomiRepo.normalizeBase(entry.repoBaseUrl),
      );

      // 5. Register in the AniyomiManager.
      final effectiveManager = manager ??
          (GetIt.instance.isRegistered<AniyomiManager>()
              ? GetIt.instance.get<AniyomiManager>()
              : null);
      effectiveManager?.registerAll(providers);
      // Sources the new version no longer has.
      final ids = {for (final p in providers) p.sourceId};
      effectiveManager?.removeWhere(
        (p) =>
            p is AniyomiProvider &&
            p.info.pkg == entry.pkg &&
            !ids.contains(p.sourceId),
      );
      if (claim && owners != null) {
        await owners.addOwner(
          ProfileSources.nsAni,
          entry.pkg,
          alreadyOnDevice: deviceHas,
        );
      }

      try {
        await old?.delete();
      } catch (_) {}
      return providers;
    } catch (e, st) {
      debugPrint('[aniyomi] installFromRepo(${entry.pkg}) failed: $e\n$st');
      await _putBack(old, apkPath);
      return [];
    }
  }

  /// An update that didn't load: the version that worked goes back.
  Future<void> _putBack(File? old, String apkPath) async {
    if (old == null) return;
    try {
      final broken = File(apkPath);
      if (await broken.exists()) await broken.delete();
      await old.rename(apkPath);
      await installExtension(apkPath);
    } catch (e) {
      debugPrint('[aniyomi] restoring $apkPath failed: $e');
    }
  }

  /// Extension APKs are multi-MB, but the shared Dio is tuned for small API
  /// calls (8s receiveTimeout) — the #1 cause of "No source loaded" was that
  /// timeout firing mid-download on slow connections (the tiny repo index
  /// still loads, so the list looks fine). Give the download a generous
  /// timeout, and if the direct raw.githubusercontent.com fetch fails (ISP
  /// blocks / rate limits), retry via the jsDelivr GitHub CDN mirror.
  static const Duration _apkDownloadTimeout = Duration(minutes: 3);

  /// Same reasoning as the transfer timeout above, for the CONNECT phase: 8s
  /// suits a search fanning out across sources, not one install the user is
  /// sat waiting on — and a mirror retry means several connections to make.
  static const Duration _apkConnectTimeout = Duration(seconds: 30);

  Future<void> _downloadApk(Dio dio, String url, String savePath) async {
    final opts = Options(
      receiveTimeout: _apkDownloadTimeout,
      sendTimeout: _apkDownloadTimeout,
      connectTimeout: _apkConnectTimeout,
    );
    // Try the direct URL first, then every GitHub-raw mirror in turn. Some
    // phones/ISPs block raw.githubusercontent.com but can reach the CDNs/proxies
    // (confirmed: OnePlus/Android 16 blocks GitHub raw, reaches jsDelivr), and
    // any single mirror can be missing a file (jsDelivr 404'd a salmanbappi apk
    // that exists on GitHub), so we fall through the whole list.
    final urls = <String>[url, ...githubMirrors(url)];
    Object? lastError;
    for (final u in urls) {
      try {
        await dio.download(u, savePath, options: opts);
        return; // first success wins
      } on DioException catch (e) {
        lastError = e;
        debugPrint(
          '[aniyomi] download mirror failed '
          '(${e.response?.statusCode ?? e.type}): $u',
        );
      }
    }
    throw lastError ?? Exception('all download mirrors failed');
  }

  /// Read-only check: fetches [repoUrl]'s index and returns updates for every
  /// installed package whose repo `code` is newer than [installedCodes]. Never
  /// throws — a failed fetch degrades to an empty list. Does NOT download APKs.
  Future<List<AniyomiUpdate>> checkRepoForUpdates(
    String repoUrl,
    Map<String, int> installedCodes, {
    Future<List<AniyomiRepoEntry>> Function(String url)? fetchIndex,
  }) async {
    try {
      final fetch = fetchIndex ?? AniyomiRepo.fetchIndex;
      final entries = await fetch(repoUrl);
      final out = <AniyomiUpdate>[];
      for (final e in entries) {
        final installed = installedCodes[e.pkg];
        if (installed != null && e.code > installed) {
          out.add(
            AniyomiUpdate(
              pkg: e.pkg,
              name: e.name,
              installedCode: installed,
              availableCode: e.code,
              availableVersion: e.version,
              entry: e,
            ),
          );
        }
      }
      return out;
    } catch (e) {
      debugPrint('[aniyomi] checkRepoForUpdates($repoUrl) failed: $e');
      return const [];
    }
  }
}

/// Rewrites a `raw.githubusercontent.com` URL to its jsDelivr CDN equivalent,
/// which is often reachable where GitHub raw is ISP-blocked or rate-limited.
/// Returns null for non-GitHub-raw URLs (nothing to mirror).
///
/// `raw.githubusercontent.com/<owner>/<repo>/<ref>/<path…>`
///   → `cdn.jsdelivr.net/gh/<owner>/<repo>@<ref>/<path…>`
String? jsdelivrMirror(String url) {
  final u = Uri.tryParse(url);
  if (u == null || u.host != 'raw.githubusercontent.com') return null;
  final segs = u.pathSegments;
  if (segs.length < 4) return null;
  final owner = segs[0];
  final repo = segs[1];
  final ref = segs[2];
  final path = segs.sublist(3).join('/');
  return 'https://cdn.jsdelivr.net/gh/$owner/$repo@$ref/$path';
}

/// GitHub-raw download mirrors, tried in order after the direct fetch fails
/// (some phones/ISPs block raw.githubusercontent.com but reach these). Returns
/// an empty list for non-GitHub-raw URLs. jsDelivr is a CDN mirror (can lag or
/// miss files); gh-proxy and statically proxy the LIVE raw URL 1:1, so they
/// serve anything GitHub raw has — the reliable fallback when jsDelivr 404s.
List<String> githubMirrors(String url) {
  final u = Uri.tryParse(url);
  if (u == null || u.host != 'raw.githubusercontent.com') return const [];
  final segs = u.pathSegments;
  if (segs.length < 4) return const [];
  final owner = segs[0];
  final repo = segs[1];
  final ref = segs[2];
  final path = segs.sublist(3).join('/');
  return [
    'https://cdn.jsdelivr.net/gh/$owner/$repo@$ref/$path',
    'https://gh-proxy.com/$url',
    'https://cdn.statically.io/gh/$owner/$repo/$ref/$path',
  ];
}
