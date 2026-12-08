import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:equatable/equatable.dart';

/// Exception raised when fetching or parsing a Nuvio repository manifest fails.
class NuvioManifestException implements Exception {
  const NuvioManifestException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Normalizes media types used by Zangetsu/Nuvio manifests and scrapers.
///
/// Accepts `'movie'`, `'movies'`, `'film'`, `'tv'`, `'series'`, `'show'`, `'shows'`.
/// Canonical playback output is `'movie'` or `'tv'`.
String normalizeNuvioMediaType(String raw) {
  final lower = raw.trim().toLowerCase();
  return switch (lower) {
    'tv' || 'series' || 'show' || 'shows' || 'episode' || 'episodes' => 'tv',
    'movie' || 'movies' || 'film' || 'films' => 'movie',
    _ => lower,
  };
}

/// Metadata for an imported Nuvio plugin repository (`manifest.json`).
class NuvioRepo extends Equatable {
  const NuvioRepo({
    required this.id,
    required this.name,
    required this.manifestUrl,
    this.description,
    this.version,
    this.author,
    required this.addedAtMs,
    required this.updatedAtMs,
    this.lastError,
  });

  final String id;
  final String name;
  final String manifestUrl;
  final String? description;
  final String? version;
  final String? author;
  final int addedAtMs;
  final int updatedAtMs;
  final String? lastError;

  NuvioRepo copyWith({
    String? name,
    String? manifestUrl,
    String? description,
    String? version,
    String? author,
    int? updatedAtMs,
    String? Function()? lastError,
  }) => NuvioRepo(
    id: id,
    name: name ?? this.name,
    manifestUrl: manifestUrl ?? this.manifestUrl,
    description: description ?? this.description,
    version: version ?? this.version,
    author: author ?? this.author,
    addedAtMs: addedAtMs,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    lastError: lastError != null ? lastError() : this.lastError,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'name': name,
    'manifestUrl': manifestUrl,
    if (description != null) 'description': description,
    if (version != null) 'version': version,
    if (author != null) 'author': author,
    'addedAtMs': addedAtMs,
    'updatedAtMs': updatedAtMs,
    if (lastError != null) 'lastError': lastError,
  };

  static NuvioRepo? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final id = (m['id'] ?? '').toString().trim();
    final manifestUrl = (m['manifestUrl'] ?? '').toString().trim();
    if (id.isEmpty || manifestUrl.isEmpty) return null;
    return NuvioRepo(
      id: id,
      name: (m['name'] ?? id).toString().trim(),
      manifestUrl: manifestUrl,
      description: _optStr(m['description']),
      version: _optStr(m['version']),
      author: _optStr(m['author']),
      addedAtMs: (m['addedAtMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (m['updatedAtMs'] as num?)?.toInt() ?? 0,
      lastError: _optStr(m['lastError']),
    );
  }

  /// Derives a collision-resistant, filesystem-safe repository ID from
  /// [manifestUrl].
  static String repoIdForUrl(String manifestUrl) {
    final normalized = manifestUrl.trim().toLowerCase();
    final digest = sha256.convert(utf8.encode(normalized)).toString();
    final uri = Uri.tryParse(manifestUrl.trim());
    final host = (uri?.host ?? 'repo')
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    final prefix = host.isEmpty ? 'repo' : host;
    return '${prefix}_${digest.substring(0, 10)}';
  }

  @override
  List<Object?> get props => [
    id,
    name,
    manifestUrl,
    description,
    version,
    author,
    addedAtMs,
    updatedAtMs,
    lastError,
  ];
}

enum NuvioSettingType { select, text, password, toggle, number, info }

class NuvioSetting extends Equatable {
  const NuvioSetting({
    required this.key,
    required this.label,
    required this.type,
    this.description,
    this.placeholder,
    this.defaultValue,
    this.options = const {},
  });

  final String key;
  final String label;
  final NuvioSettingType type;
  final String? description;
  final String? placeholder;
  final Object? defaultValue;
  final Map<Object, String> options;

  Object? normalize(Object? value) => switch (type) {
    NuvioSettingType.text || NuvioSettingType.password =>
      value is String ? value : null,
    NuvioSettingType.toggle => value is bool ? value : null,
    NuvioSettingType.number => switch (value) {
      final num n when n.isFinite => n,
      final String s => _number(s),
      _ => null,
    },
    NuvioSettingType.info => null,
    NuvioSettingType.select => options.containsKey(value) ? value : null,
  };

  static num? _number(String value) {
    final number = num.tryParse(value.trim());
    return number?.isFinite == true ? number : null;
  }

  Map<String, dynamic> toMap() => {
    'key': key,
    'label': label,
    'type': type.name,
    if (description != null) 'description': description,
    if (placeholder != null) 'placeholder': placeholder,
    if (defaultValue != null) 'default': defaultValue,
    if (options.isNotEmpty)
      'options': [
        for (final entry in options.entries)
          {'value': entry.key, 'label': entry.value},
      ],
  };

  static List<NuvioSetting> parse(Object? raw) {
    final fields = <NuvioSetting>[];
    final seen = <String>{};
    void read(Object? data, [String? mapKey]) {
      if (data is! Map) return;
      final type = switch (_optStr(data['type'])?.toLowerCase()) {
        'select' || 'dropdown' => NuvioSettingType.select,
        'text' || 'string' || 'input' || 'url' || 'textarea' =>
          NuvioSettingType.text,
        'password' || 'secret' || 'token' => NuvioSettingType.password,
        'toggle' || 'boolean' || 'bool' || 'switch' || 'checkbox' =>
          NuvioSettingType.toggle,
        'number' => NuvioSettingType.number,
        'info' || 'header' || 'heading' || 'section' || 'note' || 'description' =>
          NuvioSettingType.info,
        _ => null,
      };
      if (type == null) return;
      final key = _optStr(data['key'] ?? data['id'] ?? mapKey ?? data['name']);
      final description = _optStr(data['description']);
      final placeholder = _optStr(data['placeholder']);
      final title = _optStr(data['label'] ?? data['title'] ?? data['name']);
      if (type == NuvioSettingType.info) {
        if (title != null || description != null) {
          fields.add(NuvioSetting(
            key: '',
            label: title ?? '',
            type: type,
            description: description,
            placeholder: placeholder,
          ));
        }
        return;
      }
      if (key == null || key == '__proto__' || seen.contains(key)) return;
      final options = <Object, String>{};
      void addOption(Object? value, Object? label) {
        if (value is String || value is bool || (value is num && value.isFinite)) {
          options[value!] = _optStr(label) ?? value.toString();
        }
      }
      final rawOptions = data['options'];
      if (rawOptions is List) {
        for (final option in rawOptions) {
          if (option is Map) {
            addOption(
              option['value'] ?? option['id'] ?? option['key'] ?? option['name'],
              option['label'] ?? option['title'] ?? option['name'],
            );
          } else {
            addOption(option, null);
          }
        }
      } else if (rawOptions is Map) {
        for (final entry in rawOptions.entries) {
          addOption(entry.key, entry.value);
        }
      }
      if (type == NuvioSettingType.select && options.isEmpty) return;
      final label = title ?? key;
      final field = NuvioSetting(
        key: key,
        label: label,
        type: type,
        options: Map.unmodifiable(options),
      );
      fields.add(NuvioSetting(
        key: key,
        label: label,
        type: type,
        description: description,
        placeholder: placeholder,
        options: field.options,
        defaultValue: field.normalize(data['default'] ?? data['defaultValue']),
      ));
      seen.add(key);
    }

    if (raw is List) {
      for (final field in raw) {
        read(field);
      }
    } else if (raw is Map) {
      for (final entry in raw.entries) {
        if (entry.key is String) read(entry.value, entry.key as String);
      }
    }
    return List.unmodifiable(fields);
  }

  @override
  List<Object?> get props => [
    key, label, type, description, placeholder, defaultValue, options,
  ];
}

/// Metadata for a single JavaScript scraper inside a [NuvioRepo].
class NuvioScraper extends Equatable {
  const NuvioScraper({
    required this.uid,
    required this.repoId,
    required this.manifestId,
    required this.name,
    required this.scriptUrl,
    required this.filename,
    this.version = '',
    this.supportedTypes = const [],
    this.description,
    this.author,
    this.logo,
    this.contentLanguage,
    this.enabled = true,
    this.hasSettings = false,
    this.settingsResolved = false,
    this.settings = const [],
    required this.updatedAtMs,
  });

  /// Collision-safe ID across repos: `${repoId}:${manifestId}`.
  final String uid;
  final String repoId;
  final String manifestId;
  final String name;
  final String scriptUrl;
  final String filename;
  final String version;
  final List<String> supportedTypes;
  final String? description;
  final String? author;
  final String? logo;
  final String? contentLanguage;
  final bool enabled;
  final bool hasSettings;
  final bool settingsResolved;
  final List<NuvioSetting> settings;
  final int updatedAtMs;

  static String buildUid(String repoId, String manifestId) =>
      '$repoId:$manifestId';

  /// True when this scraper handles [mediaType] (`'movie'` or `'tv'`/`'series'`).
  ///
  /// Scrapers without declared `supportedTypes` are treated as supporting both.
  bool supportsMediaType(String mediaType) {
    if (supportedTypes.isEmpty) return true;
    final target = normalizeNuvioMediaType(mediaType);
    for (final raw in supportedTypes) {
      if (normalizeNuvioMediaType(raw) == target) return true;
    }
    return false;
  }

  NuvioScraper copyWith({
    String? name,
    String? scriptUrl,
    String? filename,
    String? version,
    List<String>? supportedTypes,
    String? description,
    String? author,
    String? logo,
    String? contentLanguage,
    bool? enabled,
    List<NuvioSetting>? settings,
    bool? settingsResolved,
    int? updatedAtMs,
  }) => NuvioScraper(
    uid: uid,
    repoId: repoId,
    manifestId: manifestId,
    name: name ?? this.name,
    scriptUrl: scriptUrl ?? this.scriptUrl,
    filename: filename ?? this.filename,
    version: version ?? this.version,
    supportedTypes: supportedTypes ?? this.supportedTypes,
    description: description ?? this.description,
    author: author ?? this.author,
    logo: logo ?? this.logo,
    contentLanguage: contentLanguage ?? this.contentLanguage,
    enabled: enabled ?? this.enabled,
    hasSettings: hasSettings,
    settingsResolved: settingsResolved ?? this.settingsResolved,
    settings: settings ?? this.settings,
    updatedAtMs: updatedAtMs ?? this.updatedAtMs,
  );

  Map<String, dynamic> toMap() => <String, dynamic>{
    'uid': uid,
    'repoId': repoId,
    'manifestId': manifestId,
    'name': name,
    'scriptUrl': scriptUrl,
    'filename': filename,
    'version': version,
    'supportedTypes': supportedTypes,
    if (description != null) 'description': description,
    if (author != null) 'author': author,
    if (logo != null) 'logo': logo,
    if (contentLanguage != null) 'contentLanguage': contentLanguage,
    'enabled': enabled,
    'hasSettings': hasSettings,
    if (settingsResolved) 'settingsResolved': true,
    if (settings.isNotEmpty) 'settings': settings.map((field) => field.toMap()).toList(),
    'updatedAtMs': updatedAtMs,
  };

  static NuvioScraper? fromMap(dynamic raw) {
    if (raw is! Map) return null;
    final m = Map<String, dynamic>.from(raw);
    final repoId = (m['repoId'] ?? '').toString().trim();
    final manifestId = (m['manifestId'] ?? '').toString().trim();
    final uid = (m['uid'] ?? buildUid(repoId, manifestId)).toString().trim();
    final scriptUrl = (m['scriptUrl'] ?? '').toString().trim();
    if (repoId.isEmpty ||
        manifestId.isEmpty ||
        uid.isEmpty ||
        scriptUrl.isEmpty) {
      return null;
    }
    final rawTypes = m['supportedTypes'];
    final types = rawTypes is List
        ? rawTypes
              .map((e) => e.toString().trim())
              .where((s) => s.isNotEmpty)
              .toList()
        : const <String>[];
    return NuvioScraper(
      uid: uid,
      repoId: repoId,
      manifestId: manifestId,
      name: (m['name'] ?? manifestId).toString().trim(),
      scriptUrl: scriptUrl,
      filename: (m['filename'] ?? scriptUrl).toString().trim(),
      version: (m['version'] ?? '').toString().trim(),
      supportedTypes: types,
      description: _optStr(m['description']),
      author: _optStr(m['author']),
      logo: _optStr(m['logo']),
      contentLanguage: _optStr(m['contentLanguage']),
      enabled: m['enabled'] != false,
      hasSettings: m['hasSettings'] == true,
      settingsResolved: m['settingsResolved'] == true,
      settings: NuvioSetting.parse(m['settings'] ?? m['config']),
      updatedAtMs: (m['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  List<Object?> get props => [
    uid,
    repoId,
    manifestId,
    name,
    scriptUrl,
    filename,
    version,
    supportedTypes,
    description,
    author,
    logo,
    contentLanguage,
    enabled,
    hasSettings,
    settingsResolved,
    settings,
    updatedAtMs,
  ];
}

/// Parsed output of a `manifest.json` document.
class ParsedNuvioManifest {
  const ParsedNuvioManifest({required this.repo, required this.scrapers});

  final NuvioRepo repo;
  final List<NuvioScraper> scrapers;
}

/// Parses Nuvio `manifest.json` payloads in both object and array formats.
abstract final class NuvioManifestParser {
  static ParsedNuvioManifest parse(
    String rawJson, {
    required String manifestUrl,
    String? repoIdOverride,
    int? nowMs,
  }) {
    final trimmedUrl = manifestUrl.trim();
    final baseUri = Uri.tryParse(trimmedUrl);
    if (baseUri == null ||
        !baseUri.hasScheme ||
        (baseUri.scheme != 'http' && baseUri.scheme != 'https') ||
        baseUri.host.isEmpty) {
      throw const NuvioManifestException('Invalid manifest URL');
    }

    final dynamic decoded;
    try {
      decoded = jsonDecode(rawJson);
    } catch (e) {
      throw NuvioManifestException('Malformed manifest JSON: $e');
    }

    final ts = nowMs ?? DateTime.now().millisecondsSinceEpoch;
    final repoId = (repoIdOverride != null && repoIdOverride.trim().isNotEmpty)
        ? repoIdOverride.trim()
        : NuvioRepo.repoIdForUrl(trimmedUrl);

    String? repoName;
    String? repoDescription;
    String? repoVersion;
    String? repoAuthor;
    final List<dynamic> rawEntries;

    if (decoded is List) {
      rawEntries = decoded;
    } else if (decoded is Map) {
      final root = Map<String, dynamic>.from(decoded);
      repoName = _optStr(root['name'] ?? root['title']);
      repoDescription = _optStr(root['description']);
      repoVersion = _optStr(root['version']);
      repoAuthor = _optStr(root['author']);
      final list = root['scrapers'] ?? root['providers'] ?? root['plugins'];
      if (list is! List) {
        throw const NuvioManifestException(
          'Manifest must contain a "scrapers" array or be a JSON array',
        );
      }
      rawEntries = list;
    } else {
      throw const NuvioManifestException(
        'Manifest root must be a JSON object or array',
      );
    }

    final seenIds = <String>{};
    final scrapers = <NuvioScraper>[];
    for (var i = 0; i < rawEntries.length; i++) {
      final item = rawEntries[i];
      if (item is! Map) continue;
      final m = Map<String, dynamic>.from(item);
      final rawFile = _optStr(
        m['filename'] ?? m['scriptUrl'] ?? m['url'] ?? m['src'] ?? m['main'],
      );
      if (rawFile == null) continue;
      final resolvedUrl = resolveScriptUrl(baseUri, rawFile);
      if (resolvedUrl == null) continue;

      final rawName = _optStr(m['name']);
      var manifestId =
          _optStr(m['id']) ?? _fallbackIdFor(rawName ?? rawFile, i);
      // Deduplicate repeated manifest IDs within the same repository so uid
      // remains strictly unique.
      if (!seenIds.add(manifestId)) continue;

      final types = _parseSupportedTypes(
        m['supportedTypes'] ?? m['types'] ?? m['mediaTypes'],
      );
      final uid = NuvioScraper.buildUid(repoId, manifestId);
      final settings = NuvioSetting.parse(m['settings'] ?? m['config']);
      scrapers.add(
        NuvioScraper(
          uid: uid,
          repoId: repoId,
          manifestId: manifestId,
          name: rawName ?? manifestId,
          scriptUrl: resolvedUrl,
          filename: rawFile,
          version: _optStr(m['version']) ?? '',
          supportedTypes: types,
          description: _optStr(m['description']),
          author: _optStr(m['author']),
          logo: _resolveOptionalUrl(baseUri, _optStr(m['logo'])),
          contentLanguage: _parseContentLanguage(m['contentLanguage']),
          enabled: m['enabled'] != false,
          hasSettings: m['hasSettings'] == true,
          settings: settings,
          settingsResolved: m['hasSettings'] == true && settings.isNotEmpty,
          updatedAtMs: ts,
        ),
      );
    }

    if (scrapers.isEmpty) {
      throw const NuvioManifestException('Manifest contains no valid scrapers');
    }

    final repo = NuvioRepo(
      id: repoId,
      name: repoName ?? _deriveRepoName(baseUri),
      manifestUrl: trimmedUrl,
      description: repoDescription,
      version: repoVersion,
      author: repoAuthor,
      addedAtMs: ts,
      updatedAtMs: ts,
    );
    return ParsedNuvioManifest(repo: repo, scrapers: scrapers);
  }

  /// Resolves relative or absolute script [filename] against [manifestUri].
  static String? resolveScriptUrl(Uri manifestUri, String filename) {
    final clean = filename.trim();
    if (clean.isEmpty) return null;
    final parsed = Uri.tryParse(clean);
    if (parsed == null) return null;
    final resolved = parsed.hasScheme ? parsed : manifestUri.resolveUri(parsed);
    if ((resolved.scheme != 'http' && resolved.scheme != 'https') ||
        resolved.host.isEmpty) {
      return null;
    }
    return resolved.toString();
  }

  static String? _resolveOptionalUrl(Uri baseUri, String? raw) {
    if (raw == null) return null;
    return resolveScriptUrl(baseUri, raw);
  }

  static List<String> _parseSupportedTypes(dynamic raw) {
    if (raw is! List) return const [];
    final out = <String>[];
    final seen = <String>{};
    for (final e in raw) {
      final t = e.toString().trim().toLowerCase();
      if (t.isEmpty) continue;
      if (seen.add(t)) out.add(t);
    }
    return out;
  }

  static String? _parseContentLanguage(dynamic raw) {
    if (raw is String) return _optStr(raw);
    if (raw is List) {
      final list = raw
          .map((e) => e.toString().trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (list.isNotEmpty) return list.join(', ');
    }
    return null;
  }

  static String _fallbackIdFor(String seed, int index) {
    final slug = seed
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9_-]+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return slug.isEmpty ? 'scraper_$index' : slug;
  }

  static String _deriveRepoName(Uri uri) {
    final segments = uri.pathSegments
        .where((s) => s.isNotEmpty && !s.toLowerCase().endsWith('.json'))
        .toList();
    if (segments.length >= 2) {
      return '${segments[0]}/${segments[1]}';
    }
    return uri.host;
  }
}

/// One console log entry emitted during Nuvio JS plugin execution.
class NuvioLogEntry extends Equatable {
  const NuvioLogEntry({
    required this.level,
    required this.message,
    this.timestampMs = 0,
  });

  final String level;
  final String message;
  final int timestampMs;

  factory NuvioLogEntry.fromMap(Map<String, dynamic> m) => NuvioLogEntry(
    level: (m['level'] ?? 'log').toString(),
    message: (m['message'] ?? '').toString(),
    timestampMs: (m['ts'] as num?)?.toInt() ?? 0,
  );

  @override
  List<Object?> get props => [level, message, timestampMs];
}

/// Result of running one Nuvio JS scraper in an isolated context.
class NuvioExecutionResult {
  const NuvioExecutionResult({
    required this.rawStreams,
    required this.elapsed,
    this.logs = const [],
    this.error,
    this.timedOut = false,
    this.cancelled = false,
  });

  final List<Map<String, dynamic>> rawStreams;
  final Duration elapsed;
  final List<NuvioLogEntry> logs;
  final String? error;
  final bool timedOut;
  final bool cancelled;

  bool get ok => error == null && !timedOut && !cancelled;
}

String? _optStr(dynamic v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}
