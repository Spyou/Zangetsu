import 'package:dio/dio.dart';

import '../logging/app_logger.dart';

enum TorboxFailure implements Exception { notCached, authError, networkError }

enum TorboxDeviceState { authorized, pending, expired }

typedef TorboxAccount = ({String? email, int? plan});
typedef TorboxDeviceToken = ({TorboxDeviceState state, String? apiKey});
typedef TorboxDeviceAuth = ({
  String deviceCode,
  String userCode,
  String verificationUrl,
  Duration interval,
  Duration lifetime,
});

class TorboxFile {
  const TorboxFile(this.id, this.name, this.size, {this.shortName});

  final int id;
  final String name;
  final int size;
  final String? shortName;
}

String? normalizeTorboxHash(String? hash) {
  final normalized = hash?.trim().toLowerCase();
  if (normalized == null) return null;
  if (RegExp(r'^[a-f0-9]{40}$').hasMatch(normalized)) return normalized;
  // Stremio also accepts base32 BTIH values.
  if (!RegExp(r'^[a-z2-7]{32}$').hasMatch(normalized)) return null;
  const alphabet = 'abcdefghijklmnopqrstuvwxyz234567';
  var bits = 0;
  var buffer = 0;
  final hex = StringBuffer();
  for (final digit in normalized.split('')) {
    buffer = (buffer << 5) | alphabet.indexOf(digit);
    bits += 5;
    if (bits >= 8) {
      bits -= 8;
      hex.write((buffer >> bits).toRadixString(16).padLeft(2, '0'));
      buffer &= (1 << bits) - 1;
    }
  }
  return hex.toString();
}

class TorboxApiClient {
  TorboxApiClient({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
              sendTimeout: const Duration(seconds: 8),
            ),
          );

  final Dio _dio;
  static const _base = 'https://api.torbox.app/v1/api';
  static const deviceUrl = 'https://torbox.app/oauth/device';

  Future<Response<dynamic>> _request(
    String path, {
    String? apiKey,
    String method = 'GET',
    Map<String, dynamic>? query,
    Object? body,
  }) async {
    try {
      return await _dio.request<dynamic>(
        '$_base/$path',
        data: body,
        queryParameters: query,
        options: Options(
          method: method,
          headers: {if (apiKey != null) 'Authorization': 'Bearer $apiKey'},
          followRedirects: false,
          validateStatus: (_) => true,
        ),
      );
    } on DioException catch (failure) {
      final response = failure.response;
      if (response != null) {
        _logResponse(response, reason: failure.type.name);
      } else {
        AppLogger.instance.log(
          '[torbox] /$path HTTP unavailable (${failure.type.name})',
          level: 'W',
        );
      }
      throw TorboxFailure.networkError;
    }
  }

  bool _isSuccess(int? status) =>
      status != null && status >= 200 && status < 300;

  Map<dynamic, dynamic> _envelope(Response<dynamic> response) {
    final data = response.data;
    return data is Map ? data : const {};
  }

  void _logResponse(Response<dynamic> response, {String? reason}) {
    final options = response.requestOptions;
    final authorization = options.headers.entries
        .where((entry) => entry.key.toLowerCase() == 'authorization')
        .firstOrNull
        ?.value;
    final body = options.data;
    final secrets = <Object?>[
      if (authorization is String)
        authorization.replaceFirst(
          RegExp(r'^Bearer\s+', caseSensitive: false),
          '',
        ),
      options.queryParameters['token'],
      if (body is Map) body['device_code'],
    ].whereType<String>().where((secret) => secret.isNotEmpty);

    String redact(Object? value) {
      var text = value is String ? value : '-';
      for (final secret in secrets) {
        for (final variant in {
          secret,
          Uri.encodeComponent(secret),
          Uri.encodeQueryComponent(secret),
        }) {
          text = text.replaceAll(
            RegExp(RegExp.escape(variant), caseSensitive: false),
            '[redacted]',
          );
        }
      }
      text = text.replaceAll(
        RegExp(r'Bearer\s+[^\s,;]+', caseSensitive: false),
        'Bearer [redacted]',
      );
      text = text.replaceAll(RegExp(r'[\r\n\t]+'), ' ');
      return text.length > 300 ? '${text.substring(0, 300)}…' : text;
    }

    final envelope = _envelope(response);
    // Use only the path. requestdl carries the API key in the query.
    AppLogger.instance.log(
      '[torbox] ${options.uri.path} HTTP ${response.statusCode ?? 'unavailable'} '
      'error=${redact(envelope['error'])} detail=${redact(envelope['detail'])}'
      '${reason == null ? '' : ' ($reason)'}',
      level: 'W',
    );
  }

  Never _malformed(Response<dynamic> response, String reason) {
    _logResponse(response, reason: reason);
    throw TorboxFailure.networkError;
  }

  Object? _data(Response<dynamic> response) {
    final envelope = _envelope(response);
    final status = response.statusCode;
    final error = _string(envelope['error'])?.toUpperCase() ?? '';
    if (error.contains('NOT_CACHED')) {
      _logResponse(response);
      throw TorboxFailure.notCached;
    }
    if (status == 401 || status == 403) {
      _logResponse(response);
      throw TorboxFailure.authError;
    }
    if (!_isSuccess(status) ||
        response.data is! Map ||
        envelope['success'] == false) {
      _logResponse(response);
      throw TorboxFailure.networkError;
    }
    return envelope['data'];
  }

  Future<TorboxAccount?> validateApiKey(String apiKey) async {
    final response = await _request('user/me', apiKey: apiKey);
    if (response.statusCode == 401) {
      _logResponse(response);
      return null;
    }
    final data = _data(response);
    if (data is! Map) _malformed(response, 'missing account');
    return (email: _string(data['email']), plan: _int(data['plan']));
  }

  Future<TorboxDeviceAuth> startDeviceAuth({String app = 'Zangetsu'}) async {
    final response = await _request(
      'user/auth/device/start',
      query: {'app': app},
    );
    final data = _data(response);
    if (data is! Map) _malformed(response, 'missing device authorization');
    final deviceCode = _string(data['device_code']);
    final userCode = _string(data['code'] ?? data['user_code']);
    if (deviceCode == null || userCode == null) {
      _malformed(response, 'missing device or user code');
    }
    final verification = Uri.tryParse(_string(data['verification_url']) ?? '');
    final expiresAt = DateTime.tryParse(_string(data['expires_at']) ?? '');
    return (
      deviceCode: deviceCode,
      userCode: userCode,
      verificationUrl:
          verification?.scheme == 'https' && verification?.host == 'torbox.app'
          ? verification.toString()
          : deviceUrl,
      interval: Duration(seconds: (_int(data['interval']) ?? 5).clamp(2, 60)),
      lifetime:
          expiresAt?.difference(DateTime.now()) ??
          Duration(seconds: _int(data['expires_in']) ?? 600),
    );
  }

  Future<TorboxDeviceToken> pollDeviceAuth(String deviceCode) async {
    final response = await _request(
      'user/auth/device/token',
      method: 'POST',
      body: {'device_code': deviceCode},
    );
    final envelope = _envelope(response);
    final data = envelope['data'];
    final key = data is Map
        ? _string(data['access_token'] ?? data['api_key'])
        : null;
    if (_isSuccess(response.statusCode) &&
        envelope['success'] != false &&
        key != null) {
      return (state: TorboxDeviceState.authorized, apiKey: key);
    }
    final error = '${envelope['error']} ${envelope['detail']}'.toLowerCase();
    if (error.contains('expired') || response.statusCode == 410) {
      _logResponse(response, reason: 'device authorization expired');
      return (state: TorboxDeviceState.expired, apiKey: null);
    }
    if (error.contains('pending') ||
        error.contains('not authorized') ||
        error.contains('not been used') ||
        error.contains('not used yet') ||
        error.contains('scan the code') ||
        response.statusCode == 404 ||
        response.statusCode == 409 ||
        response.statusCode == 425 ||
        response.statusCode == 202 ||
        response.statusCode == 429 ||
        response.statusCode == 403) {
      if (!_isSuccess(response.statusCode)) {
        _logResponse(response, reason: 'device authorization pending');
      }
      return (state: TorboxDeviceState.pending, apiKey: null);
    }
    _malformed(response, 'device authorization failed');
  }

  Future<Set<String>> checkCached(String apiKey, List<String> hashes) async {
    final normalized = hashes
        .map(normalizeTorboxHash)
        .whereType<String>()
        .toSet()
        .toList();
    final cached = <String>{};
    for (var offset = 0; offset < normalized.length; offset += 80) {
      final chunk = normalized.skip(offset).take(80).toList();
      final response = await _request(
        'torrents/checkcached',
        apiKey: apiKey,
        method: 'POST',
        query: {'format': 'object'},
        body: {'hashes': chunk},
      );
      final data = _data(response);
      if (data is! Map && data is! List)
        _malformed(response, 'missing cache data');
      if (data is Map) {
        for (final entry in data.entries) {
          if (entry.value is! Map && entry.value != true) continue;
          final matched = normalizeTorboxHash(_string(entry.key));
          if (matched != null) cached.add(matched);
          _collectItemHashes(entry.value, cached);
        }
      } else if (data is List) {
        for (final item in data) {
          _collectItemHashes(item, cached);
        }
      }
    }
    return cached.intersection(normalized.toSet());
  }

  void _collectItemHashes(Object? item, Set<String> cached) {
    if (item is! Map) return;
    for (final entry in item.entries) {
      final field = entry.key
          .toString()
          .replaceAll(RegExp(r'[_-]'), '')
          .toLowerCase();
      if (!const {
        'hash',
        'alternativehash',
        'alternativehashes',
        'althash',
        'althashes',
      }.contains(field)) {
        continue;
      }
      final values = entry.value is List ? entry.value as List : [entry.value];
      cached.addAll(
        values
            .map((value) => normalizeTorboxHash(_string(value)))
            .whereType<String>(),
      );
    }
  }

  Future<int> createTorrent(
    String apiKey,
    String magnet, {
    bool addOnlyIfCached = true,
  }) async {
    final response = await _request(
      'torrents/createtorrent',
      apiKey: apiKey,
      method: 'POST',
      body: FormData.fromMap({
        'magnet': magnet,
        'add_only_if_cached': addOnlyIfCached.toString(),
        'allow_zip': 'false',
      }),
    );
    final data = _data(response);
    final id = data is Map
        ? _int(data['torrent_id']) ??
              _int(data['queued_id']) ??
              _int(data['id'])
        : null;
    if (id == null) _malformed(response, 'missing torrent ID');
    return id;
  }

  Future<List<TorboxFile>> getTorrent(String apiKey, int torrentId) async {
    Future<Response<dynamic>> fetch() => _request(
      'torrents/mylist',
      apiKey: apiKey,
      query: {'id': torrentId, 'bypass_cache': true},
    );

    List<dynamic> filesFor(Object? data) {
      final torrent = switch (data) {
        Map item => item,
        List items =>
          items
                  .whereType<Map>()
                  .where((item) => _int(item['id']) == torrentId)
                  .firstOrNull ??
              items.whereType<Map>().firstOrNull,
        _ => null,
      };
      final files = torrent?['files'];
      return files is List ? files : const [];
    }

    var response = await fetch();
    var files = filesFor(_data(response));
    if (files.isEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
      response = await fetch();
      files = filesFor(_data(response));
      if (files.isEmpty)
        _malformed(response, 'missing torrent files after retry');
    }
    return [
      for (final file in files)
        if (file is Map)
          TorboxFile(
            _int(file['id']) ?? -1,
            _string(file['name']) ?? '',
            _int(file['size']) ?? 0,
            shortName: _string(file['short_name']),
          )
        else
          const TorboxFile(-1, '', 0),
    ];
  }

  Future<String> requestDownloadLink(
    String apiKey, {
    required int torrentId,
    required int fileId,
  }) async {
    final response = await _request(
      'torrents/requestdl',
      apiKey: apiKey,
      query: {
        'token': apiKey,
        'torrent_id': torrentId,
        'file_id': fileId,
        'zip_link': 'false',
        'redirect': 'false',
        'append_name': 'false',
      },
    );
    final url = _string(_data(response));
    final uri = url == null ? null : Uri.tryParse(url);
    if (url == null ||
        uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      _malformed(response, 'invalid download URL');
    }
    return url;
  }
}

String? _string(Object? value) =>
    value is String && value.isNotEmpty ? value : null;
int? _int(Object? value) => value is int ? value : int.tryParse('$value');
