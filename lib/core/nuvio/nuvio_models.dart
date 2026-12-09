// Adapted from PR #232 by Goutam Bohra (frmewtwo).

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:equatable/equatable.dart';

const String nuvioSourceId = 'nuvio';

final _nuvioTarget = RegExp(r'^(nuvio|nuvio_repo):([0-9a-f]{32})$');

bool isNuvioId(String id) => parseNuvioTarget(id) != null;

String _targetKey(String value) => md5.convert(utf8.encode(value)).toString();

String nuvioScraperSourceId(String uid) => 'nuvio:${_targetKey(uid)}';

String nuvioRepoSourceId(String manifestUrl) =>
    'nuvio_repo:${_targetKey(manifestUrl)}';

/// The scraper field carries a hashed UID. Resolve it against installed scrapers.
({String? scraperUid, String? repoKey})? parseNuvioTarget(String id) {
  if (id == nuvioSourceId) return (scraperUid: null, repoKey: null);
  final match = _nuvioTarget.firstMatch(id);
  if (match == null || match.end != id.length) return null;
  return match[1] == 'nuvio'
      ? (scraperUid: match[2], repoKey: null)
      : (scraperUid: null, repoKey: match[2]);
}

class NuvioManifestException implements Exception {
  const NuvioManifestException(this.message);

  final String message;

  @override
  String toString() => message;
}

String normalizeNuvioManifestUrl(String raw) {
  final input = raw.trim();
  if (input.isEmpty) {
    throw const NuvioManifestException('Enter a repository URL.');
  }

  final uri = Uri.tryParse(
    RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(input)
        ? input
        : 'https://$input',
  );
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      RegExp(r'\s').hasMatch(input)) {
    throw const NuvioManifestException(
      'Enter a valid HTTP or HTTPS repository URL.',
    );
  }

  final path = uri.path.replaceFirst(RegExp(r'/+$'), '');
  return uri
      .replace(
        path: path.endsWith('/manifest.json') ? path : '$path/manifest.json',
      )
      .removeFragment()
      .toString();
}

String nuvioScraperUid(String manifestUrl, String scraperId) =>
    '${manifestUrl.toLowerCase()}:$scraperId';

String normalizeNuvioType(String raw) =>
    _movieOrTv(raw) ?? (throw ArgumentError('Expected a movie or TV type.'));

String? _movieOrTv(String raw) => switch (raw.trim().toLowerCase()) {
  'movie' || 'movies' || 'film' => 'movie',
  'series' || 'show' || 'shows' || 'tv' => 'tv',
  _ => null,
};

class NuvioManifest extends Equatable {
  const NuvioManifest({
    required this.name,
    required this.version,
    this.description,
    this.author,
    required this.scrapers,
  });

  final String name;
  final String version;
  final String? description;
  final String? author;
  final List<NuvioScraperInfo> scrapers;

  static NuvioManifest parse(String json) {
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      throw const NuvioManifestException('Manifest contains invalid JSON.');
    }
    if (decoded is! Map<String, dynamic>) {
      throw const NuvioManifestException('Manifest must be an object.');
    }
    final scrapers = decoded['scrapers'];
    if (scrapers is! List || scrapers.isEmpty) {
      throw const NuvioManifestException('Manifest must contain scrapers.');
    }

    final validScrapers = <NuvioScraperInfo>[];
    for (final scraper in scrapers) {
      try {
        validScrapers.add(NuvioScraperInfo._parse(scraper));
      } on NuvioManifestException {
        continue;
      }
    }
    if (validScrapers.isEmpty) {
      throw const NuvioManifestException('Manifest has no valid scrapers.');
    }

    return NuvioManifest(
      name: _requiredString(decoded, 'name'),
      version: _requiredString(decoded, 'version'),
      description: _optional<String>(decoded, 'description'),
      author: _optional<String>(decoded, 'author'),
      scrapers: List.unmodifiable(validScrapers),
    );
  }

  @override
  List<Object?> get props => [name, version, description, author, scrapers];
}

class NuvioScraperInfo extends Equatable {
  const NuvioScraperInfo({
    required this.id,
    required this.name,
    required this.version,
    required this.filename,
    this.description,
    this.supportedTypes = const ['movie', 'tv'],
    this.enabled = true,
    this.hasSettings = false,
    this.logo,
    this.contentLanguage = const [],
    this.supportedPlatforms,
    this.disabledPlatforms,
  });

  final String id;
  final String name;
  final String version;
  final String filename;
  final String? description;
  final List<String> supportedTypes;
  final bool enabled;
  final bool hasSettings;
  final String? logo;
  final List<String> contentLanguage;
  final List<String>? supportedPlatforms;
  final List<String>? disabledPlatforms;

  static NuvioScraperInfo _parse(Object? value) {
    if (value is! Map<String, dynamic>) {
      throw const NuvioManifestException('Each scraper must be an object.');
    }

    return NuvioScraperInfo(
      id: _requiredString(value, 'id'),
      name: _requiredString(value, 'name'),
      version: _requiredString(value, 'version'),
      filename: _requiredString(value, 'filename'),
      description: _optional<String>(value, 'description'),
      supportedTypes:
          _stringList(value, 'supportedTypes') ?? const ['movie', 'tv'],
      enabled: _optional<bool>(value, 'enabled') ?? true,
      hasSettings: _optional<bool>(value, 'hasSettings') ?? false,
      logo: _optional<String>(value, 'logo'),
      contentLanguage: _stringList(value, 'contentLanguage') ?? const [],
      supportedPlatforms: _stringList(value, 'supportedPlatforms'),
      disabledPlatforms: _stringList(value, 'disabledPlatforms'),
    );
  }

  bool supportsType(String t) {
    final type = _movieOrTv(t);
    return type != null && supportedTypes.any((raw) => _movieOrTv(raw) == type);
  }

  bool supportsPlatform(String p) {
    final platform = p.toLowerCase();
    bool matches(String value) => value.toLowerCase() == platform;
    return (supportedPlatforms?.any(matches) ?? true) &&
        !(disabledPlatforms?.any(matches) ?? false);
  }

  @override
  List<Object?> get props => [
    id,
    name,
    version,
    filename,
    description,
    supportedTypes,
    enabled,
    hasSettings,
    logo,
    contentLanguage,
    supportedPlatforms,
    disabledPlatforms,
  ];
}

T? _optional<T>(Map<String, dynamic> fields, String key) {
  final value = fields[key];
  if (value == null) return null;
  if (value is T) return value;
  throw NuvioManifestException('Invalid manifest field "$key".');
}

String _requiredString(Map<String, dynamic> fields, String key) {
  final value = _optional<String>(fields, key)?.trim();
  if (value == null || value.isEmpty) {
    throw NuvioManifestException('Missing manifest field "$key".');
  }
  return value;
}

List<String>? _stringList(Map<String, dynamic> fields, String key) {
  final values = _optional<List<dynamic>>(fields, key);
  if (values == null) return null;
  if (values.any((value) => value is! String)) {
    throw NuvioManifestException('Invalid manifest field "$key".');
  }
  return List<String>.unmodifiable(values);
}

class NuvioQuery extends Equatable {
  const NuvioQuery({
    required this.tmdbId,
    required this.mediaType,
    this.season,
    this.episode,
  });

  final String tmdbId;
  final String mediaType;
  final int? season;
  final int? episode;

  @override
  List<Object?> get props => [tmdbId, mediaType, season, episode];
}

class NuvioStream extends Equatable {
  const NuvioStream({
    required this.url,
    required this.title,
    this.quality,
    this.size,
    this.language,
    this.provider,
    this.headers,
    this.subtitles = const [],
  });

  final String url;
  final String title;
  final String? quality;
  final String? size;
  final String? language;
  final String? provider;
  final Map<String, String>? headers;
  final List<NuvioSubtitle> subtitles;

  @override
  List<Object?> get props => [
    url,
    title,
    quality,
    size,
    language,
    provider,
    headers,
    subtitles,
  ];
}

class NuvioSubtitle extends Equatable {
  const NuvioSubtitle({required this.url, required this.language, this.name});

  final String url;
  final String language;
  final String? name;

  @override
  List<Object?> get props => [url, language, name];
}
