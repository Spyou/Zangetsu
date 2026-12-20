import 'dart:io';

import 'package:dio/dio.dart';
import 'package:path_provider/path_provider.dart';

import '../di/injector.dart';
import 'playback_prefs.dart';
import 'subtitle_download_service.dart';

/// One subtitle hit from an OpenSubtitles search. [fileId] is what the
/// `/download` endpoint needs to mint a one-time download link; [name] is a
/// human label for the list row (release / file name), [language] the 2-letter
/// code (e.g. `en`).
/// Where a subtitle search hit comes from.
enum SubtitleSource { openSubtitles, subDl }

class SubtitleSearchResult {
  const SubtitleSearchResult({
    required this.id,
    required this.name,
    required this.language,
    required this.fileId,
    this.format,
    this.source = SubtitleSource.openSubtitles,
    this.zipUrl,
    this.downloads,
    this.hearingImpaired = false,
    this.aiTranslated = false,
  });

  /// Which site the hit came from; decides how it is downloaded.
  final SubtitleSource source;

  /// SubDL only: the subtitle's ZIP (relative to SubDL's CDN).
  final String? zipUrl;

  /// How many times it was downloaded (OpenSubtitles only) — a rough quality signal.
  final int? downloads;

  /// Subtitles that also describe sounds ([HI]).
  final bool hearingImpaired;

  /// Machine/AI translated, so likely lower quality.
  final bool aiTranslated;

  /// The subtitle entry id (`data[].id`).
  final String id;

  /// Display name — release/movie name, falling back to the file name.
  final String name;

  /// 2-letter language code as returned by the API.
  final String language;

  /// `data[].attributes.files[0].file_id` — required to request a download.
  final int fileId;

  /// File extension reported by the API (`srt`/`vtt`), when known.
  final String? format;
}

/// Thrown for any user-actionable OpenSubtitles failure so the UI can surface a
/// readable message (missing key, quota exhausted, network error).
class SubtitleSearchException implements Exception {
  const SubtitleSearchException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Online subtitle search + download via the OpenSubtitles REST API
/// (https://api.opensubtitles.com/api/v1). Requires a free API key, stored in
/// [PlaybackPrefs.subtitleApiKey] and entered by the user in Settings.
///
/// Flow: `GET /subtitles?query=&languages=` to search, then
/// `POST /download` with the chosen `file_id` to obtain a temporary link, then
/// fetch that link to a temp file and return its local path.
class SubtitleSearchService {
  SubtitleSearchService({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 20),
            ),
          );

  final Dio _dio;

  static const String _base = 'https://api.opensubtitles.com/api/v1';

  /// A descriptive User-Agent — OpenSubtitles requires (and rate-limits by) one.
  static const String _userAgent = 'Zangetsu v1.0.0';

  PlaybackPrefs get _prefs => sl<PlaybackPrefs>();

  String get _apiKey {
    final key = _prefs.subtitleApiKey.trim();
    if (key.isEmpty) {
      throw const SubtitleSearchException(
        'Add an OpenSubtitles API key in Settings',
      );
    }
    return key;
  }

  Map<String, String> _headers() => {
    'Api-Key': _apiKey,
    'User-Agent': _userAgent,
    'Accept': 'application/json',
  };

  /// Searches OpenSubtitles and SubDL together and returns one merged list.
  ///
  /// [language] is a 2-letter code (default `en`); pass an empty string for all
  /// languages. For a series pass [isTv] with [season] and [episode], so only
  /// that episode's subtitles come back. A source without a key is skipped;
  /// one that fails does not hide the other's results. Throws only when
  /// nothing could be searched, or every source failed and nothing was found.
  Future<List<SubtitleSearchResult>> search(
    String query, {
    String language = 'en',
    String? imdbId,
    int? tmdbId,
    bool isTv = false,
    int? season,
    int? episode,
    Set<SubtitleSource>? sources,
  }) async {
    final q = query.trim();
    final hasId = (imdbId?.trim().isNotEmpty ?? false) || tmdbId != null;
    if (q.isEmpty && !hasId) return const [];
    // [sources] null = both. A source that was not asked for is treated as unkeyed.
    final wantOs =
        sources == null || sources.contains(SubtitleSource.openSubtitles);
    final wantSubDl = sources == null || sources.contains(SubtitleSource.subDl);
    final osKey = wantOs ? _prefs.subtitleApiKey.trim() : '';
    final subDlKey = wantSubDl ? SubtitleDownloadService.ownSubDlKey : '';
    if (osKey.isEmpty && subDlKey.isEmpty) {
      throw SubtitleSearchException(
        sources == null
            ? 'Add an OpenSubtitles or SubDL API key in Settings'
            : wantOs
            ? 'Add an OpenSubtitles API key in Settings'
            : 'Add your SubDL API key in Settings',
      );
    }

    Object? firstError;
    Future<List<SubtitleSearchResult>> guard(
      Future<List<SubtitleSearchResult>> job,
    ) async {
      try {
        return await job;
      } catch (e) {
        firstError ??= e;
        return const [];
      }
    }

    final lists = await Future.wait([
      if (osKey.isNotEmpty)
        guard(
          _searchOpenSubtitles(
            q,
            language: language,
            imdbId: imdbId,
            tmdbId: tmdbId,
            isTv: isTv,
            season: season,
            episode: episode,
          ),
        ),
      if (subDlKey.isNotEmpty)
        guard(
          _searchSubDl(
            subDlKey,
            q,
            language: language,
            imdbId: imdbId,
            tmdbId: tmdbId,
            isTv: isTv,
            season: season,
            episode: episode,
          ),
        ),
    ]);
    final merged = _interleave(lists);
    if (merged.isEmpty && firstError != null) {
      throw firstError is SubtitleSearchException
          ? firstError as SubtitleSearchException
          : SubtitleSearchException('Subtitle search failed: $firstError');
    }
    return merged;
  }

  /// Takes one hit from each source in turn, so neither source buries the other.
  static List<SubtitleSearchResult> _interleave(
    List<List<SubtitleSearchResult>> lists,
  ) {
    final out = <SubtitleSearchResult>[];
    final longest = lists.fold<int>(0, (m, l) => l.length > m ? l.length : m);
    for (var i = 0; i < longest; i++) {
      for (final l in lists) {
        if (i < l.length) out.add(l[i]);
      }
    }
    return out;
  }

  /// IMDb id as OpenSubtitles wants it: digits only (no `tt`), or null.
  static String? _imdbDigits(String? imdbId) {
    final d = (imdbId ?? '').replaceAll(RegExp(r'\D'), '');
    return d.isEmpty ? null : d;
  }

  Future<List<SubtitleSearchResult>> _searchOpenSubtitles(
    String q, {
    required String language,
    String? imdbId,
    int? tmdbId,
    required bool isTv,
    int? season,
    int? episode,
  }) async {
    final lang = language.trim();
    final base = <String, dynamic>{
      if (lang.isNotEmpty) 'languages': lang,
      'order_by': 'download_count',
      'order_direction': 'desc',
    };
    final imdb = _imdbDigits(imdbId);

    // 1. By id: the most exact. For a series the ids are the SHOW's, which
    //    OpenSubtitles calls `parent_*`; season/episode pick the episode.
    if (imdb != null || tmdbId != null) {
      final byId = <String, dynamic>{
        ...base,
        if (isTv) ...{
          if (imdb != null)
            'parent_imdb_id': imdb
          else
            'parent_tmdb_id': tmdbId,
          // ignore: use_null_aware_elements
          if (season != null) 'season_number': season,
          // ignore: use_null_aware_elements
          if (episode != null) 'episode_number': episode,
          'type': 'episode',
        } else ...{
          if (imdb != null) 'imdb_id': imdb else 'tmdb_id': tmdbId,
          'type': 'movie',
        },
      };
      final r = await _osQuery(byId, language: lang);
      if (r.isNotEmpty) return r;
    }

    // 2. By title (the ids found nothing, or there were none).
    if (q.isEmpty) return const [];
    if (isTv && (season != null || episode != null)) {
      final r = await _osQuery({
        ...base,
        'query': q,
        // ignore: use_null_aware_elements
        if (season != null) 'season_number': season,
        // ignore: use_null_aware_elements
        if (episode != null) 'episode_number': episode,
      }, language: lang);
      if (r.isNotEmpty) return r;
    }

    // 3. Title only, the plain search.
    return _osQuery({...base, 'query': q}, language: lang);
  }

  Future<List<SubtitleSearchResult>> _osQuery(
    Map<String, dynamic> params, {
    required String language,
  }) async {
    final headers = _headers();
    try {
      final res = await _dio.get<Map<String, dynamic>>(
        '$_base/subtitles',
        queryParameters: params,
        options: Options(headers: headers),
      );
      final data = (res.data?['data'] as List?) ?? const [];
      final out = <SubtitleSearchResult>[];
      final seen = <int>{};
      for (final item in data) {
        if (item is! Map) continue;
        final attrs = item['attributes'];
        if (attrs is! Map) continue;
        final files = attrs['files'];
        if (files is! List || files.isEmpty) continue;
        final first = files.first;
        if (first is! Map) continue;
        final fileId = (first['file_id'] as num?)?.toInt();
        if (fileId == null || !seen.add(fileId)) continue;
        final fileName = (first['file_name'] as String?)?.trim();
        final release = (attrs['release'] as String?)?.trim();
        final name = (release?.isNotEmpty ?? false)
            ? release!
            : (fileName?.isNotEmpty ?? false)
            ? fileName!
            : 'Subtitle';
        out.add(
          SubtitleSearchResult(
            id: (item['id'] ?? fileId).toString(),
            name: name,
            language: (attrs['language'] as String?)?.trim() ?? language,
            fileId: fileId,
            format: (attrs['format'] as String?)?.trim(),
            downloads: (attrs['download_count'] as num?)?.toInt(),
            hearingImpaired: attrs['hearing_impaired'] == true,
            aiTranslated:
                attrs['ai_translated'] == true ||
                attrs['machine_translated'] == true,
          ),
        );
      }
      // Machine translations last; the API already ordered by downloads.
      return [
        ...out.where((r) => !r.aiTranslated),
        ...out.where((r) => r.aiTranslated),
      ];
    } on DioException catch (e) {
      throw SubtitleSearchException(_dioMessage(e, 'search'));
    }
  }

  Future<List<SubtitleSearchResult>> _searchSubDl(
    String key,
    String q, {
    required String language,
    String? imdbId,
    int? tmdbId,
    required bool isTv,
    int? season,
    int? episode,
  }) async {
    final lang = language.trim().toUpperCase();
    final imdbDigits = _imdbDigits(imdbId);

    Future<List<SubtitleSearchResult>> run(Map<String, dynamic> ids) async {
      try {
        final res = await _dio.get<Map<String, dynamic>>(
          'https://api.subdl.com/api/v1/subtitles',
          queryParameters: {
            'api_key': key,
            'type': isTv ? 'tv' : 'movie',
            'subs_per_page': 30,
            if (lang.isNotEmpty) 'languages': lang,
            ...ids,
            if (isTv && season != null) 'season_number': season,
            if (isTv && episode != null) 'episode_number': episode,
          },
        );
        final subs = res.data?['subtitles'];
        if (subs is! List) return const [];
        final out = <SubtitleSearchResult>[];
        final seen = <String>{};
        for (final item in subs) {
          if (item is! Map) continue;
          final url = (item['url'] as String?)?.trim() ?? '';
          if (url.isEmpty || !seen.add(url)) continue;
          // A season pack's ZIP holds every episode; we would pick the wrong file.
          if (isTv && episode != null) {
            if (item['full_season'] == true) continue;
            final ep = (item['episode'] as num?)?.toInt();
            if (ep != null && ep > 0 && ep != episode) continue;
          }
          final raw = ((item['language'] ?? item['lang']) as String?)?.trim();
          final name = ((item['release_name'] ?? item['name']) as String?)
              ?.trim();
          out.add(
            SubtitleSearchResult(
              id: url,
              name: (name?.isNotEmpty ?? false) ? name! : 'Subtitle',
              language: (raw != null && raw.length == 2)
                  ? raw.toLowerCase()
                  : (language.trim().isNotEmpty
                        ? language.trim()
                        : (raw ?? '')),
              fileId: 0,
              source: SubtitleSource.subDl,
              zipUrl: url,
              hearingImpaired: item['hi'] == true,
            ),
          );
        }
        return out;
      } on DioException catch (e) {
        final code = e.response?.statusCode;
        if (code == 401 || code == 403) {
          throw const SubtitleSearchException(
            'SubDL rejected the API key. Check it in Settings.',
          );
        }
        throw SubtitleSearchException(_dioMessage(e, 'search'));
      }
    }

    if (imdbDigits != null || tmdbId != null) {
      final r = await run(
        imdbDigits != null ? {'imdb_id': 'tt$imdbDigits'} : {'tmdb_id': tmdbId},
      );
      if (r.isNotEmpty) return r;
    }
    if (q.isEmpty) return const [];
    return run({'film_name': q});
  }

  /// Resolves a temporary download link for [result] via `POST /download`, then
  /// fetches it into the app's temp directory and returns the local file path.
  /// The file is named after the subtitle id with the reported extension so
  /// media_kit detects the format.
  Future<String> download(SubtitleSearchResult result) async {
    if (result.source == SubtitleSource.subDl) {
      final fetcher = SubtitleDownloadService();
      final path = await fetcher.fetchSubDl(
        result.zipUrl ?? '',
        name: result.name,
      );
      if (path == null) {
        throw SubtitleSearchException(
          fetcher.lastDownloadStatus == 404
              ? 'That subtitle is no longer on SubDL. Try another one'
              : "Couldn't download that subtitle from SubDL",
        );
      }
      return path;
    }
    final headers = _headers(); // throws early if no key
    String link;
    try {
      final res = await _dio.post<Map<String, dynamic>>(
        '$_base/download',
        data: {'file_id': result.fileId},
        options: Options(
          headers: {...headers, 'Content-Type': 'application/json'},
        ),
      );
      final url = res.data?['link'] as String?;
      if (url == null || url.isEmpty) {
        throw const SubtitleSearchException('No download link returned');
      }
      link = url;
    } on DioException catch (e) {
      throw SubtitleSearchException(_dioMessage(e, 'download'));
    }

    try {
      final ext = (result.format?.isNotEmpty ?? false) ? result.format! : 'srt';
      final dir = await getTemporaryDirectory();
      final path =
          '${dir.path}/os_sub_${result.fileId}.${ext.replaceAll('.', '')}';
      final bytes = await _dio.get<List<int>>(
        link,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'User-Agent': _userAgent},
        ),
      );
      final body = bytes.data;
      if (body == null || body.isEmpty) {
        throw const SubtitleSearchException('Downloaded subtitle was empty');
      }
      await File(path).writeAsBytes(body, flush: true);
      return path;
    } on SubtitleSearchException {
      rethrow;
    } on DioException catch (e) {
      throw SubtitleSearchException(_dioMessage(e, 'download'));
    } catch (e) {
      throw SubtitleSearchException('Could not save subtitle: $e');
    }
  }

  /// Turns a Dio error into a friendly, actionable message.
  String _dioMessage(DioException e, String phase) {
    final code = e.response?.statusCode;
    if (code == 401 || code == 403) {
      return 'OpenSubtitles rejected the API key. Check it in Settings.';
    }
    if (code == 406 || code == 429) {
      return 'OpenSubtitles download limit reached — try again later.';
    }
    if (e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.connectionError) {
      return 'Network error — check your connection and try again.';
    }
    return 'Subtitle $phase failed${code != null ? ' ($code)' : ''}.';
  }
}
