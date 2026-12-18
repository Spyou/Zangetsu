import 'package:dio/dio.dart';

import '../../core/environment.dart';

/// A MangaBaka series for a comment thread: its id, and its MAL id when
/// MangaBaka knows one (then the MAL thread is used, so a series never ends
/// up with two threads).
typedef MangabakaMatch = ({int id, int? malId});

final _notWord = RegExp(r'[^\p{L}\p{N}]', unicode: true);

String _norm(Object? t) => '$t'.toLowerCase().replaceAll(_notWord, '');

/// The one series that IS [title], or null when there is any doubt.
///
/// A wrong match would put people's comments on a different series, so this
/// is strict on purpose: the whole title must match (ignoring case and
/// punctuation), the kind must agree (a novel is not its manga, and the other
/// way round), the series must be live, and exactly one series may qualify.
/// The series' own titles are tried first; the long tail of alternate titles
/// only when none of those match.
MangabakaMatch? pickMangabaka(
  List<dynamic> rows,
  String title, {
  required bool novel,
}) {
  final want = _norm(title);
  if (want.length < 2) return null;

  final first = <int, Map>{}; // title, romanized, native
  final other = <int, Map>{}; // alternate titles
  for (final r in rows) {
    if (r is! Map) continue;
    final id = r['id'];
    if (id is! int) continue;
    if (r['state'] != null && r['state'] != 'active') continue;
    if (r['merged_with'] != null) continue;
    final isNovel = '${r['type']}'.toLowerCase() == 'novel';
    if (isNovel != novel) continue;

    if ([
      r['title'],
      r['romanized_title'],
      r['native_title'],
    ].any((t) => t is String && _norm(t) == want)) {
      first[id] = r;
      continue;
    }
    final alt = r['secondary_titles'];
    if (alt is Map &&
        alt.values.any(
          (list) =>
              list is List &&
              list.any((e) => e is Map && _norm(e['title']) == want),
        )) {
      other[id] = r;
    }
  }
  final hit = first.isNotEmpty ? first : other;
  if (hit.length != 1) return null;
  final row = hit.values.single;
  return (id: row['id'] as int, malId: _malId(row));
}

int? _malId(Map row) {
  final src = row['source'];
  final mal = src is Map ? src['my_anime_list'] : null;
  final id = mal is Map ? mal['id'] : null;
  final n = id is int ? id : int.tryParse('$id');
  return n != null && n > 0 ? n : null;
}

typedef MangabakaSearch = Future<List<dynamic>> Function(String query);

final _dio = Dio(
  BaseOptions(
    connectTimeout: const Duration(seconds: 8),
    receiveTimeout: const Duration(seconds: 8),
  ),
);

/// MangaBaka's public search: no account needed. Only a real 200 counts as an
/// answer. The API allows a handful of searches in a row, then replies 429
/// with a `retry-after`: wait that long once, then give up (the caller does
/// not remember a failure, so the next open tries again).
Future<List<dynamic>> searchMangabaka(
  String q, {
  Dio? dio,
  Future<void> Function(Duration)? wait,
}) async {
  final client = dio ?? _dio;
  Response<dynamic>? res;
  for (var attempt = 0; attempt < 2; attempt++) {
    res = await client.get<dynamic>(
      '${Environment.mangabakaApi}/v1/series/search',
      queryParameters: {'q': q, 'limit': 20},
      options: Options(validateStatus: (s) => s != null && s < 500),
    );
    if (res.statusCode != 429 || attempt == 1) break;
    final after = int.tryParse(res.headers.value('retry-after') ?? '') ?? 10;
    await (wait ?? Future<void>.delayed)(Duration(seconds: after.clamp(1, 10)));
  }
  final data = res!.data;
  if (res.statusCode != 200 || data is! Map || data['data'] is! List) {
    throw StateError('mangabaka search ${res.statusCode}');
  }
  return data['data'] as List;
}

final _cache = <String, MangabakaMatch?>{};

/// Looks a title up on MangaBaka. A clear answer (found, or not found) is
/// remembered for the session; a network failure is not, so a flaky
/// connection doesn't stick.
Future<MangabakaMatch?> mangabakaForTitle(
  String title, {
  required bool novel,
  MangabakaSearch? search,
}) async {
  final key = '$novel|${_norm(title)}';
  if (_cache.containsKey(key)) return _cache[key];
  try {
    final found = pickMangabaka(
      await (search ?? searchMangabaka)(title.trim()),
      title,
      novel: novel,
    );
    return _cache[key] = found;
  } catch (_) {
    return null;
  }
}

/// For tests.
void clearMangabakaCache() => _cache.clear();
