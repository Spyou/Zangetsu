/// Resolves custom poster URL patterns by replacing placeholders with the
/// identifiers a title actually carries.
///
/// The placeholder syntax follows the one poster-URL patterns commonly use (see
/// NOTICE.md), so an existing pattern keeps working unchanged.
///
/// Supported placeholders:
///
/// **Native / universal**
/// - `{id}`        full metadata id (`tt0137523`, `tmdb:1396`, `mal:1535`)
/// - `{id_type}`   id namespace: `imdb`, `tmdb`, `tvdb`, `kitsu`, `anilist`,
///                 `mal`, `anidb`
/// - `{typed_id}`  id formatted for RPDB-style services: `tt0137523` for IMDb,
///                 `movie-1396` / `series-1396` for TMDB and TVDB
/// - `{type}`      `movie` or `series`
/// - `{shape}`     `poster`, `landscape` or `square`
///
/// **Per-service**
/// - `{imdb_id}`, `{tmdb_id}`, `{tvdb_id}`, `{kitsu_id}`, `{anilist_id}`,
///   `{mal_id}`, `{anidb_id}`
///
/// Every placeholder has an optional form (`{imdb_id?}`): a missing value
/// becomes an empty string instead of aborting the URL. Required placeholders
/// with no value make [resolve] return null, which callers treat as "keep the
/// original poster".
///
/// Pipe syntax (`{imdb_id|tmdb_id|tvdb_id}`) picks the first id that exists.
/// RPDB-family hosts (ratingposterdb.com, aioratings.com, top-posters.com,
/// btttr.cc) additionally try imdb -> tmdb -> tvdb when the declared id is
/// missing.
class CustomPosterUrlResolver {
  CustomPosterUrlResolver._();

  static const Set<String> knownPlaceholders = {
    'id',
    'id_type',
    'typed_id',
    'type',
    'shape',
    'imdb_id',
    'tmdb_id',
    'tvdb_id',
    'kitsu_id',
    'anilist_id',
    'mal_id',
    'anidb_id',
  };

  static const List<String> _rpdbDomains = [
    'ratingposterdb.com',
    'aioratings.com',
    'top-posters.com',
    'btttr.cc',
  ];

  /// All ids extracted from a title.
  static CustomPosterIds extractIds(
    String metaId, {
    String? explicitImdbId,
    String? explicitTmdbId,
    String? explicitTvdbId,
    String? explicitKitsuId,
    String? explicitAnilistId,
    String? explicitMalId,
    String? explicitAnidbId,
  }) {
    String? imdbId;
    String? tmdbId;
    String? tvdbId;
    String? kitsuId;
    String? anilistId;
    String? malId;
    String? anidbId;

    final id = metaId.trim();
    if (id.startsWith('tt')) {
      imdbId = id;
    } else if (id.startsWith('tmdb:')) {
      tmdbId = _stripKindPrefix(id.substring(5));
    } else if (id.startsWith('tvdb:')) {
      tvdbId = id.substring(5);
    } else if (id.startsWith('kitsu:')) {
      kitsuId = id.substring(6);
    } else if (id.startsWith('anilist:')) {
      anilistId = id.substring(8);
    } else if (id.startsWith('al:')) {
      anilistId = id.substring(3);
    } else if (id.startsWith('mal:')) {
      malId = id.substring(4);
    } else if (id.startsWith('anidb:')) {
      anidbId = id.substring(6);
    } else if (id.startsWith('movie:') || id.startsWith('series:')) {
      // Stremio ids: `movie:tt0137523`, `series:tt0903747`. Verified ids are
      // IMDb; custom addon ids stay opaque and simply resolve to nothing.
      final raw = id.substring(id.indexOf(':') + 1);
      if (raw.startsWith('tt')) imdbId = raw;
    } else if (id.startsWith('tracker:')) {
      // Tracker services (AniList/MAL/Simkl) store their My List items under
      // internal ids such as `tracker:anilist:16498`,
      // `tracker:anilist:manga:123`, `tracker:mal:1535` and
      // `tracker:simkl:99999`. For AniList/MAL the trailing numeric segment
      // is the canonical id in that namespace; a Simkl id is not a metadata
      // id any poster service understands, so it yields nothing here and
      // the canonical id (if any) comes from the explicit ids below.
      final parts = id.split(':');
      // Exactly three parts: manga ids (`tracker:anilist:manga:123`) number
      // separately from anime, so they must not be read as anime ids.
      if (parts.length == 3 && RegExp(r'^\d+$').hasMatch(parts.last)) {
        if (parts[1] == 'anilist') {
          anilistId = parts.last;
        } else if (parts[1] == 'mal') {
          malId = parts.last;
        }
      }
    }

    if (_notBlank(explicitImdbId)) imdbId = explicitImdbId!.trim();
    if (_notBlank(explicitTmdbId)) tmdbId = explicitTmdbId!.trim();
    if (_notBlank(explicitTvdbId)) tvdbId = explicitTvdbId!.trim();
    if (_notBlank(explicitKitsuId)) kitsuId = explicitKitsuId!.trim();
    if (_notBlank(explicitAnilistId)) anilistId = explicitAnilistId!.trim();
    if (_notBlank(explicitMalId)) malId = explicitMalId!.trim();
    if (_notBlank(explicitAnidbId)) anidbId = explicitAnidbId!.trim();

    // A `tracker:` id is internal storage, not a metadata id a poster
    // service can look up. Replace it with the first canonical id the
    // title carries so `{id}`/`{id_type}` (derived from `id`) send e.g.
    // `anilist:16498` instead of `tracker:anilist:16498`. With no
    // canonical id, `{id}` is empty and a required `{id}` pattern
    // resolves to null (keep original poster) rather than 404ing.
    var resolvedId = metaId;
    if (id.startsWith('tracker:')) {
      resolvedId = '';
      if (_notBlank(imdbId)) {
        resolvedId = imdbId!.trim();
      } else if (_notBlank(tmdbId)) {
        resolvedId = 'tmdb:${tmdbId!.trim()}';
      } else if (_notBlank(tvdbId)) {
        resolvedId = 'tvdb:${tvdbId!.trim()}';
      } else if (_notBlank(anilistId)) {
        resolvedId = 'anilist:${anilistId!.trim()}';
      } else if (_notBlank(malId)) {
        resolvedId = 'mal:${malId!.trim()}';
      } else if (_notBlank(kitsuId)) {
        resolvedId = 'kitsu:${kitsuId!.trim()}';
      } else if (_notBlank(anidbId)) {
        resolvedId = 'anidb:${anidbId!.trim()}';
      }
    }

    return CustomPosterIds(
      id: resolvedId,
      imdbId: imdbId,
      tmdbId: tmdbId,
      tvdbId: tvdbId,
      kitsuId: kitsuId,
      anilistId: anilistId,
      malId: malId,
      anidbId: anidbId,
    );
  }

  /// Resolve [pattern] for [ids].
  ///
  /// Returns null when the pattern is blank, a required placeholder has no
  /// value, or the result is not an http(s) URL — callers then keep the
  /// original poster, so no request is made for a title that cannot match.
  static String? resolve(
    String pattern,
    CustomPosterIds ids,
    String type, {
    String shape = 'poster',
  }) {
    if (pattern.trim().isEmpty) return null;
    final prepared = _preparedFor(pattern);
    if (prepared.tokens.isEmpty) {
      final decoded = prepared.decoded.trim();
      return _isHttpUrl(decoded) ? decoded : null;
    }

    final result = prepared.rpdb
        ? _resolveRpdbWithFallback(
            prepared.decoded,
            prepared.tokens,
            ids,
            type,
            shape,
          )
        : _fill(prepared.decoded, prepared.tokens, ids, type, shape);

    if (result == null) return null;
    final trimmed = result.trim();
    return _isHttpUrl(trimmed) ? trimmed : null;
  }

  /// True when [pattern] declares `{shape}` (so it can supply landscape art).
  static bool patternSupportsShape(String pattern) {
    if (pattern.trim().isEmpty) return false;
    final prepared = _preparedFor(pattern);
    return prepared.tokens.any((t) => t.keys.contains('shape'));
  }

  /// Human-readable validation for the settings field. Null means valid;
  /// an empty pattern is valid (it means "not configured").
  static String? validatePattern(String pattern) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) return null;

    final uri = Uri.tryParse(trimmed);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return 'Enter a full URL starting with http:// or https://';
    }
    if (RegExp(r'\s').hasMatch(trimmed)) {
      return 'The URL cannot contain spaces';
    }

    final decoded = _decodePatternPlaceholders(trimmed);
    var depth = 0;
    for (final unit in decoded.codeUnits) {
      if (unit == 0x7B) depth++; // {
      if (unit == 0x7D) depth--; // }
      if (depth < 0) return 'Unmatched } in the URL pattern';
    }
    if (depth != 0) return 'Unmatched { in the URL pattern';

    final tokens = _scanTokens(decoded);
    if (decoded.contains('{') && tokens.isEmpty) {
      return 'Placeholders look like {imdb_id} or {tmdb_id}';
    }
    for (final token in tokens) {
      for (final key in token.keys) {
        if (!knownPlaceholders.contains(key)) {
          return 'Unknown placeholder {$key}';
        }
      }
    }
    return null;
  }

  // -- Internal --

  static bool _notBlank(String? value) =>
      value != null && value.trim().isNotEmpty;

  /// `tmdb:tv:76479` (a settings-preview id) and `tmdb:1396` both yield the
  /// numeric id, not `tv:76479`.
  static String _stripKindPrefix(String raw) {
    if (raw.startsWith('tv:')) return raw.substring(3);
    if (raw.startsWith('movie:')) return raw.substring(6);
    return raw;
  }

  static bool _isHttpUrl(String value) {
    if (!(value.startsWith('http://') || value.startsWith('https://'))) {
      return false;
    }
    final uri = Uri.tryParse(value);
    return uri != null && uri.host.isNotEmpty;
  }

  static final Map<String, _Prepared> _preparedCache = {};

  static _Prepared _preparedFor(String pattern) {
    final cached = _preparedCache[pattern];
    if (cached != null) return cached;

    final decoded = _decodePatternPlaceholders(pattern);
    final prepared = _Prepared(
      decoded,
      _scanTokens(decoded),
      _rpdbDomains.any((domain) => decoded.contains(domain)),
    );
    if (_preparedCache.length > 32) _preparedCache.clear();
    _preparedCache[pattern] = prepared;
    return prepared;
  }

  static String _decodePatternPlaceholders(String pattern) {
    if (!pattern.contains('%')) return pattern;
    return pattern
        .replaceAll(RegExp('%7B', caseSensitive: false), '{')
        .replaceAll(RegExp('%7D', caseSensitive: false), '}')
        .replaceAll(RegExp('%7C', caseSensitive: false), '|');
  }

  static String? _fill(
    String decoded,
    List<_Token> tokens,
    CustomPosterIds ids,
    String type,
    String shape,
  ) {
    if (tokens.isEmpty) return decoded;
    final raw = _extractRawIdAndType(ids);
    final typedId = _formatTypedId(raw.id, raw.type, type);
    final url = StringBuffer();
    var cursor = 0;
    for (final token in tokens) {
      url.write(decoded.substring(cursor, token.start));
      final appended = _appendToken(
        url,
        decoded,
        token,
        ids,
        raw.id,
        raw.type,
        typedId,
        type,
        shape,
      );
      if (!appended) return null;
      cursor = token.end;
    }
    url.write(decoded.substring(cursor));
    return url.toString();
  }

  static bool _appendToken(
    StringBuffer url,
    String decoded,
    _Token token,
    CustomPosterIds ids,
    String rawId,
    String rawType,
    String typedId,
    String type,
    String shape,
  ) {
    if (token.keys.length > 1) {
      for (final key in token.keys) {
        final value = _lookup(key, ids, rawId, rawType, typedId, type, shape);
        if (value == null || value.isEmpty) continue;
        url.write(value);
        return true;
      }
      return false;
    }

    final value = _lookup(
      token.keys.first,
      ids,
      rawId,
      rawType,
      typedId,
      type,
      shape,
    );
    if (value == null) {
      // Unknown placeholder: leave it exactly as written.
      url.write(decoded.substring(token.start, token.end));
      return true;
    }
    if (value.isEmpty && !token.optional) return false;
    url.write(value);
    return true;
  }

  /// `null` means "not a known placeholder, leave as written".
  static String? _lookup(
    String key,
    CustomPosterIds ids,
    String rawId,
    String rawType,
    String typedId,
    String type,
    String shape,
  ) => switch (key) {
    'id' => ids.id,
    'id_type' => rawType,
    'typed_id' => typedId,
    'type' => type,
    'shape' => shape,
    'imdb_id' => ids.imdbId ?? '',
    'tmdb_id' => ids.tmdbId ?? '',
    'tvdb_id' => ids.tvdbId ?? '',
    'kitsu_id' => ids.kitsuId ?? '',
    'anilist_id' => ids.anilistId ?? '',
    'mal_id' => ids.malId ?? '',
    'anidb_id' => ids.anidbId ?? '',
    _ => null,
  };

  static List<_Token> _scanTokens(String decoded) {
    if (!decoded.contains('{')) return const [];
    final tokens = <_Token>[];
    var index = 0;
    while (index < decoded.length) {
      final open = decoded.indexOf('{', index);
      if (open < 0) break;
      final close = decoded.indexOf('}', open + 1);
      if (close < 0) break;
      final token = _parseToken(decoded, open, close);
      if (token != null) {
        tokens.add(token);
        index = close + 1;
      } else {
        index = open + 1;
      }
    }
    return tokens;
  }

  static _Token? _parseToken(String decoded, int open, int close) {
    if (close <= open + 1) return null;
    final optional = decoded[close - 1] == '?';
    final nameEnd = optional ? close - 1 : close;
    if (nameEnd <= open + 1) return null;

    final keys = <String>[];
    var partStart = open + 1;
    for (var cursor = partStart; cursor <= nameEnd; cursor++) {
      final atEnd = cursor == nameEnd;
      final pipe = !atEnd && decoded[cursor] == '|';
      if (!atEnd && !pipe && !_isPlaceholderChar(decoded[cursor])) {
        return null;
      }
      if (atEnd || pipe) {
        if (cursor == partStart) return null;
        keys.add(decoded.substring(partStart, cursor));
        partStart = cursor + 1;
      }
    }
    if (keys.isEmpty) return null;
    return _Token(open, close + 1, optional, keys);
  }

  static bool _isPlaceholderChar(String char) {
    final code = char.codeUnitAt(0);
    return (code >= 0x61 && code <= 0x7A) || code == 0x5F;
  }

  /// Raw id without namespace prefix, plus its namespace.
  static ({String id, String type}) _extractRawIdAndType(CustomPosterIds ids) {
    final metaId = ids.id.trim();
    if (metaId.startsWith('tt')) return (id: metaId, type: 'imdb');
    if (metaId.startsWith('movie:') || metaId.startsWith('series:')) {
      final raw = metaId.substring(metaId.indexOf(':') + 1);
      if (raw.startsWith('tt')) return (id: raw, type: 'imdb');
      return (id: raw, type: 'unknown');
    }
    if (metaId.contains(':')) {
      final colon = metaId.indexOf(':');
      final prefix = metaId.substring(0, colon);
      final raw = _stripKindPrefix(metaId.substring(colon + 1));
      return (id: raw, type: prefix == 'al' ? 'anilist' : prefix);
    }
    return (id: metaId, type: 'unknown');
  }

  static String _formatTypedId(
    String rawId,
    String idType,
    String contentType,
  ) {
    if (idType == 'imdb') return rawId;
    if (idType == 'tmdb' || idType == 'tvdb') {
      final prefix = contentType == 'movie' ? 'movie' : 'series';
      return '$prefix-$rawId';
    }
    return rawId;
  }

  static String? _resolveRpdbWithFallback(
    String pattern,
    List<_Token> tokens,
    CustomPosterIds ids,
    String type,
    String shape,
  ) {
    final direct = _fill(pattern, tokens, ids, type, shape);
    if (direct != null) return direct;

    final typePrefix = type == 'movie' ? 'movie' : 'series';
    final fallbacks = <String>[];

    if (pattern.contains('{imdb_id}')) {
      if (_notBlank(ids.tmdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/imdb/', '/tmdb/')
              .replaceAll('{imdb_id}', '$typePrefix-${ids.tmdbId}'),
        );
      }
      if (_notBlank(ids.tvdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/imdb/', '/tvdb/')
              .replaceAll('{imdb_id}', '$typePrefix-${ids.tvdbId}'),
        );
      }
    } else if (pattern.contains('{tmdb_id}') ||
        pattern.contains('{type}-{tmdb_id}')) {
      if (_notBlank(ids.imdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/tmdb/', '/imdb/')
              .replaceAll('$typePrefix-{tmdb_id}', ids.imdbId!)
              .replaceAll('{tmdb_id}', ids.imdbId!),
        );
      }
      if (_notBlank(ids.tvdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/tmdb/', '/tvdb/')
              .replaceAll('{tmdb_id}', ids.tvdbId!),
        );
      }
    } else if (pattern.contains('{tvdb_id}') ||
        pattern.contains('{type}-{tvdb_id}')) {
      if (_notBlank(ids.imdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/tvdb/', '/imdb/')
              .replaceAll('$typePrefix-{tvdb_id}', ids.imdbId!)
              .replaceAll('{tvdb_id}', ids.imdbId!),
        );
      }
      if (_notBlank(ids.tmdbId)) {
        fallbacks.add(
          pattern
              .replaceAll('/tvdb/', '/tmdb/')
              .replaceAll('{tvdb_id}', ids.tmdbId!),
        );
      }
    }

    for (final fallback in fallbacks) {
      final resolved = _fill(fallback, _scanTokens(fallback), ids, type, shape);
      if (resolved != null) return resolved;
    }
    return null;
  }
}

class CustomPosterIds {
  const CustomPosterIds({
    required this.id,
    this.imdbId,
    this.tmdbId,
    this.tvdbId,
    this.kitsuId,
    this.anilistId,
    this.malId,
    this.anidbId,
  });

  final String id;
  final String? imdbId;
  final String? tmdbId;
  final String? tvdbId;
  final String? kitsuId;
  final String? anilistId;
  final String? malId;
  final String? anidbId;

  @override
  bool operator ==(Object other) =>
      other is CustomPosterIds &&
      other.id == id &&
      other.imdbId == imdbId &&
      other.tmdbId == tmdbId &&
      other.tvdbId == tvdbId &&
      other.kitsuId == kitsuId &&
      other.anilistId == anilistId &&
      other.malId == malId &&
      other.anidbId == anidbId;

  @override
  int get hashCode => Object.hash(
    id,
    imdbId,
    tmdbId,
    tvdbId,
    kitsuId,
    anilistId,
    malId,
    anidbId,
  );
}

class _Token {
  const _Token(this.start, this.end, this.optional, this.keys);

  final int start;
  final int end;
  final bool optional;
  final List<String> keys;
}

class _Prepared {
  const _Prepared(this.decoded, this.tokens, this.rpdb);

  final String decoded;
  final List<_Token> tokens;
  final bool rpdb;
}
