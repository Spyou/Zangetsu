import 'dart:convert';
import 'package:watch_app/core/hive/safe_box.dart';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../profiles/profile_sources.dart';

/// A single source entry inside a provider repo manifest. Matches the
/// minimal v1 manifest schema.
class RepoSource {
  RepoSource({
    required this.id,
    required this.name,
    required this.version,
    required this.type,
    required this.lang,
    required this.file,
    this.logo,
    this.nsfw = false,
  });

  /// Stable id used in URLs / source-switcher rows. Lowercase, no spaces.
  final String id;
  final String name;
  final String version;

  /// `'anime'` or `'movie'`.
  final String type;
  final String lang;

  /// Relative path to the .js file (joined against the manifest's
  /// directory at install time) or an absolute http(s) URL.
  final String file;
  final String? logo;
  final bool nsfw;

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'version': version,
    'type': type,
    'lang': lang,
    'file': file,
    if (logo != null) 'logo': logo,
    if (nsfw) 'nsfw': true,
  };

  factory RepoSource.fromJson(Map<String, dynamic> j) => RepoSource(
    id: (j['id'] as String).trim(),
    name: (j['name'] as String).trim(),
    version: (j['version'] as String?) ?? '1.0.0',
    type: (j['type'] as String?) ?? 'anime',
    lang: (j['lang'] as String?) ?? 'en',
    file: (j['file'] as String).trim(),
    logo: j['logo'] as String?,
    nsfw: (j['nsfw'] as bool?) ?? false,
  );
}

/// One tracked provider repo. Manifest is refreshed via [fetchAndCache]
/// on first-use and pull-to-refresh; otherwise the cached copy renders
/// instantly.
class ProviderRepo {
  ProviderRepo({
    required this.url,
    required this.name,
    required this.description,
    required this.sources,
    required this.lastSyncedAt,
    this.customName,
  });

  /// Manifest URL — `https://.../index.json` style.
  final String url;

  /// Display name straight from the manifest. Use [displayName] in UI
  /// — it falls back to this when no [customName] override is set.
  final String name;
  final String description;
  final List<RepoSource> sources;
  final DateTime lastSyncedAt;

  /// User-set local override for [name]. When non-null and non-empty,
  /// it wins everywhere the repo's name appears in the UI. Persisted
  /// alongside the cached manifest; survives `fetchAndCache` refreshes
  /// so manifest pulls don't clobber a user's rename.
  final String? customName;

  /// What to render in the UI. Override beats manifest name.
  String get displayName {
    final c = customName?.trim();
    if (c != null && c.isNotEmpty) return c;
    return name;
  }

  Map<String, dynamic> toJson() => {
    'url': url,
    'name': name,
    'description': description,
    'sources': sources.map((s) => s.toJson()).toList(),
    'lastSyncedAt': lastSyncedAt.toIso8601String(),
    if (customName != null) 'customName': customName,
  };

  factory ProviderRepo.fromJson(Map<String, dynamic> j) => ProviderRepo(
    url: j['url'] as String,
    name: (j['name'] as String?) ?? 'Unnamed repo',
    description: (j['description'] as String?) ?? '',
    sources: ((j['sources'] as List<dynamic>?) ?? const [])
        .whereType<Map>()
        .map((m) => RepoSource.fromJson(Map<String, dynamic>.from(m)))
        .toList(),
    lastSyncedAt:
        DateTime.tryParse(j['lastSyncedAt'] as String? ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    customName: (j['customName'] as String?)?.trim().isNotEmpty == true
        ? (j['customName'] as String).trim()
        : null,
  );
}

class ProviderRepoException implements Exception {
  ProviderRepoException(this.message);
  final String message;
  @override
  String toString() => 'ProviderRepoException: $message';
}

/// Local registry of provider repos (Cloudstream-style discovery). The
/// app keeps a Hive list of repo URLs + their cached manifests; the
/// Sources screen renders one section per repo, and tapping Install
/// inside that section calls [ProviderRegistry.install] with the
/// resolved file URL.
///
/// Manifests are JSON files listing every source the repo offers:
/// `{name, description, sources:[{id,name,version,type,lang,file,logo,nsfw}]}`.
class ProviderReposRegistry {
  ProviderReposRegistry({required this.dio, this.profiles});

  final Dio dio;

  /// Which profile added which repo. Null keeps the old one-list-for-all
  /// behaviour (tests, anything built without profiles).
  final ProfileSources? profiles;

  static const String boxName = 'provider_repos';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map> get _box => Hive.box<Map>(boxName);

  /// The repos the ACTIVE profile has added.
  List<ProviderRepo> getAll() {
    final p = profiles;
    if (p == null) return getAllRaw();
    return [
      for (final r in getAllRaw())
        if (p.isVisible(ProfileSources.nsRepo, r.url)) r,
    ];
  }

  /// Every repo on the device, whoever added it. For background work and
  /// manifest lookups, which must not depend on who is signed in.
  List<ProviderRepo> getAllRaw() {
    final out = <ProviderRepo>[];
    for (final raw in _box.values) {
      try {
        out.add(ProviderRepo.fromJson(Map<String, dynamic>.from(raw)));
      } catch (e) {
        debugPrint('ProviderReposRegistry.getAll: corrupt entry — $e');
      }
    }
    // Sort so the user's most-recently-synced repo floats to the top.
    out.sort((a, b) => b.lastSyncedAt.compareTo(a.lastSyncedAt));
    return out;
  }

  ProviderRepo? get(String url) {
    final raw = _box.get(url);
    if (raw == null) return null;
    try {
      return ProviderRepo.fromJson(Map<String, dynamic>.from(raw));
    } catch (_) {
      return null;
    }
  }

  bool has(String url) => _box.containsKey(url);

  /// Fetches the manifest at [url], parses it, persists it. Throws
  /// [ProviderRepoException] on HTTP / parse failure so the UI can show
  /// a meaningful error.
  ///
  /// [customName] is used only on first-time fetches — refreshes
  /// preserve the existing override (if any) so manifest pulls don't
  /// clobber a user's rename.
  ///
  /// [claim] adds the repo to the active profile's list. Background refreshes
  /// of repos someone already has pass false so they can't hand it to whoever
  /// happens to be signed in.
  Future<ProviderRepo> fetchAndCache(
    String url, {
    String? customName,
    bool claim = true,
  }) async {
    final trimmed = url.trim();
    if (trimmed.isEmpty) {
      throw ProviderRepoException('Repo URL is empty');
    }
    // Preserve any existing customName across refreshes; only the explicit
    // [customName] argument (passed at first-add or via setCustomName)
    // can change it.
    final existing = get(trimmed);
    final resolvedCustomName = customName?.trim().isNotEmpty == true
        ? customName!.trim()
        : existing?.customName;
    try {
      // raw.githubusercontent.com caches index.json on its CDN for ~5 min, so a
      // refresh right after a push would otherwise show a stale manifest (no
      // update). A cache-buster query + no-cache header forces the latest.
      final sep = trimmed.contains('?') ? '&' : '?';
      final fetchUrl =
          '$trimmed${sep}_=${DateTime.now().millisecondsSinceEpoch}';
      final response = await dio.get<String>(
        fetchUrl,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {'Cache-Control': 'no-cache'},
        ),
      );
      final body = response.data;
      if (body == null || body.isEmpty) {
        throw ProviderRepoException('Empty manifest response');
      }
      final json = jsonDecode(body) as Map<String, dynamic>;
      final repo = ProviderRepo(
        url: trimmed,
        name: (json['name'] as String?) ?? 'Unnamed repo',
        description: (json['description'] as String?) ?? '',
        sources: ((json['sources'] as List<dynamic>?) ?? const [])
            .whereType<Map>()
            .map((m) => RepoSource.fromJson(Map<String, dynamic>.from(m)))
            .toList(),
        customName: resolvedCustomName,
        lastSyncedAt: DateTime.now(),
      );
      final wasThere = _box.containsKey(trimmed);
      await _box.put(trimmed, repo.toJson());
      if (claim) {
        await profiles?.addOwner(
          ProfileSources.nsRepo,
          trimmed,
          alreadyOnDevice: wasThere,
        );
      }
      return repo;
    } on DioException catch (e) {
      throw ProviderRepoException(
        'HTTP ${e.response?.statusCode ?? '?'}: ${e.message ?? e.toString()}',
      );
    } on FormatException catch (e) {
      throw ProviderRepoException('Manifest is not valid JSON: ${e.message}');
    }
  }

  /// Removes a repo from the registry. Already-installed sources from
  /// that repo are NOT uninstalled — they stay in the user's library
  /// until they manually remove them.
  ///
  /// With profiles, this only takes the repo off the active profile's list; the
  /// manifest is deleted once no profile has it.
  Future<void> remove(String url) async {
    final p = profiles;
    if (p != null && !await p.removeOwner(ProfileSources.nsRepo, url)) return;
    await _box.delete(url);
  }

  /// Sets (or clears) the user's display-name override for [url].
  /// Pass an empty/whitespace string to clear and revert to the
  /// manifest's own name.
  Future<void> setCustomName(String url, String? name) async {
    final existing = get(url);
    if (existing == null) return;
    final trimmed = name?.trim();
    final resolved = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    final updated = ProviderRepo(
      url: existing.url,
      name: existing.name,
      description: existing.description,
      sources: existing.sources,
      lastSyncedAt: existing.lastSyncedAt,
      customName: resolved,
    );
    await _box.put(url, updated.toJson());
  }

  /// Resolves a [RepoSource]'s relative `file` into a full URL by
  /// joining against the manifest's directory.
  ///
  /// e.g. manifest at `https://x/y/index.json` + file `allanime.js`
  ///   → `https://x/y/allanime.js`. Absolute http(s) `file` passes through.
  String resolveFileUrl(ProviderRepo repo, RepoSource source) {
    // Absolute URL → use as-is. Lets a repo point at sources hosted
    // elsewhere.
    if (source.file.startsWith('http://') ||
        source.file.startsWith('https://')) {
      return source.file;
    }
    final uri = Uri.parse(repo.url);
    final segs = List<String>.from(uri.pathSegments);
    if (segs.isNotEmpty) segs.removeLast(); // drop `index.json`
    final dir = segs.isEmpty ? '' : '${segs.join('/')}/';
    return uri.replace(path: '/$dir${source.file}').toString();
  }

  /// A source's optional `logo`, joined the same way [resolveFileUrl] joins
  /// `file`. Null when the manifest declares none.
  static String? resolveLogoUrl(ProviderRepo repo, RepoSource source) {
    final logo = source.logo;
    if (logo == null || logo.isEmpty) return null;
    if (logo.startsWith('http://') || logo.startsWith('https://')) return logo;
    final uri = Uri.parse(repo.url);
    final segs = List<String>.from(uri.pathSegments);
    if (segs.isNotEmpty) segs.removeLast(); // drop `index.json`
    final dir = segs.isEmpty ? '' : '${segs.join('/')}/';
    return uri.replace(path: '/$dir$logo').toString();
  }

  Stream<BoxEvent> watch() => _box.watch();
}
