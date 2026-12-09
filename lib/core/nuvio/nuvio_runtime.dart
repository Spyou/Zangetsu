import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart';

import '../provider/js_engine.dart';
import 'nuvio_models.dart';

class NuvioHttpRequest {
  const NuvioHttpRequest({
    required this.url,
    this.method = 'GET',
    this.headers = const {},
    this.body,
    this.bodyBase64,
    this.followRedirects = true,
    this.cancelToken,
  });

  final String url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final String? bodyBase64;
  final bool followRedirects;
  final CancelToken? cancelToken;
}

class NuvioHttpResponse {
  const NuvioHttpResponse({
    required this.status,
    required this.statusText,
    required this.url,
    required this.body,
    this.bodyBase64,
    this.headers = const {},
  });

  final int status;
  final String statusText;
  final String url;
  final String body;
  final String? bodyBase64;
  final Map<String, String> headers;
}

const _maxBytes = 2 * 1024 * 1024;
const _pumpInterval = Duration(milliseconds: 25);

JavascriptRuntime _defaultRuntime() => getJavascriptRuntime(xhr: false);

class NuvioRuntime {
  NuvioRuntime({
    required Future<NuvioHttpResponse> Function(NuvioHttpRequest) fetch,
    int maxConcurrent = 4,
    int Function()? concurrency,
    Duration scrapeTimeout = const Duration(seconds: 15),
    JavascriptRuntime Function()? runtimeFactory,
  }) : _fetch = fetch,
       _concurrency = concurrency ?? _fixed(maxConcurrent),
       _scrapeTimeout = scrapeTimeout,
       _runtimeFactory = runtimeFactory ?? _defaultRuntime;

  final Future<NuvioHttpResponse> Function(NuvioHttpRequest) _fetch;
  final int Function() _concurrency;

  static int Function() _fixed(int n) {
    RangeError.checkValueInInterval(n, 1, 10);
    return () => n;
  }

  final Duration _scrapeTimeout;
  final JavascriptRuntime Function() _runtimeFactory;
  final _runs = <Completer<void>>{};
  Completer<void> _slot = Completer<void>();
  int _active = 0;
  bool _disposed = false;

  Future<List<NuvioStream>> run({
    required String code,
    required String scraperUid,
    required NuvioQuery query,
    List<String> declaredTypes = const [],
    Map<String, dynamic> settings = const {},
    String? tmdbApiKey,
    CancelToken? cancel,
  }) async =>
      await runForLinkSheet(
        code: code,
        scraperUid: scraperUid,
        query: query,
        declaredTypes: declaredTypes,
        settings: settings,
        tmdbApiKey: tmdbApiKey,
        cancel: cancel,
      ) ??
      [];

  Future<List<NuvioStream>?> runForLinkSheet({
    required String code,
    required String scraperUid,
    required NuvioQuery query,
    List<String> declaredTypes = const [],
    Map<String, dynamic> settings = const {},
    String? tmdbApiKey,
    CancelToken? cancel,
  }) async {
    final type =
        query.mediaType == 'tv' &&
            query.season != null &&
            query.episode != null &&
            declaredTypes.any((value) => value.toLowerCase() == 'series')
        ? 'series'
        : query.mediaType;
    final args = [query.tmdbId, type, query.season, query.episode];
    final result = await _invoke(
      code,
      scraperUid,
      'getStreams',
      args,
      settings,
      tmdbApiKey,
      cancel,
    );
    return result == null ? null : parseNuvioStreams(result);
  }

  Future<List<Map<String, dynamic>>> settingsLayout({
    required String code,
    required String scraperUid,
    Map<String, dynamic> settings = const {},
  }) async {
    final result = await _invoke(
      code,
      scraperUid,
      'onSettings',
      const [],
      settings,
      null,
      null,
    );
    return result is List
        ? result.whereType<Map<String, dynamic>>().toList()
        : [];
  }

  Future<Object?> _invoke(
    String code,
    String uid,
    String method,
    List<Object?> args,
    Map<String, dynamic> settings,
    String? apiKey,
    CancelToken? cancel,
  ) async {
    if (_disposed || (cancel?.isCancelled ?? false)) return null;
    final stop = Completer<void>();
    _runs.add(stop);
    void finish() {
      if (!stop.isCompleted) stop.complete();
    }

    unawaited(cancel?.whenCancel.then((_) => finish()));
    try {
      while (_active >= _concurrency().clamp(1, 10) && !stop.isCompleted) {
        await Future.any([_slot.future, stop.future]);
      }
      if (stop.isCompleted) return null;
      _active++;
      final elapsed = Stopwatch()..start();
      final timer = Timer(_scrapeTimeout, finish);
      try {
        final assets = await Future.any<List<String>?>([
          Future.wait([
            rootBundle.loadString('assets/js/lnreader_cheerio.js'),
            rootBundle.loadString('assets/js/nuvio_harness.js'),
            rootBundle.loadString('assets/js/nuvio_cryptojs.js'),
          ]),
          stop.future.then((_) => null),
        ]);
        if (assets == null || stop.isCompleted) return null;
        final script =
            '''
globalThis.SCRAPER_ID = ${jsonEncode(uid)};
globalThis.SCRAPER_SETTINGS = ${jsonEncode(settings)};
${apiKey == null ? '' : 'globalThis.TMDB_API_KEY = ${jsonEncode(apiKey)};'}
__nuvioStart(() => {
  const module = {exports:{}};
  const exports = module.exports;
  (function(module, exports) {
$code
  })(module, exports);
  const method = ${jsonEncode(method)};
  const owner = typeof module.exports[method] === 'function' ? module.exports : globalThis;
  return owner[method]?.(...${jsonEncode(args)});
});
''';
        final random = Random.secure();
        final entropy = base64Encode(
          List.generate(4096, (_) => random.nextInt(256)),
        );
        final source = [
          'globalThis.__nuvioEntropy = ${jsonEncode(entropy)};',
          ...assets,
          script,
        ];
        if (JsEngine.runsOffUiIsolate) {
          return await _runIsolated(source, stop);
        }
        // The engine runs synchronous JS to completion before Dart can stop it.
        final result = await _pump(
          source,
          _runtimeFactory,
          (request) => _request(request, stop),
          stop,
        );
        return elapsed.elapsed < _scrapeTimeout ? result : null;
      } finally {
        timer.cancel();
        finish();
        _active--;
        final slot = _slot;
        _slot = Completer<void>();
        slot.complete();
      }
    } catch (_) {
      return null;
    } finally {
      _runs.remove(stop);
    }
  }

  Future<Object?> _runIsolated(
    List<String> source,
    Completer<void> stop,
  ) async {
    final port = ReceivePort();
    final result = Completer<Object?>();
    Isolate? worker;
    SendPort? reply;
    port.listen((message) async {
      if (stop.isCompleted || result.isCompleted) return;
      if (message is SendPort) {
        reply = message;
      } else if (message is Map<String, dynamic>) {
        final response = await _request(message, stop);
        if (!stop.isCompleted && !result.isCompleted) {
          reply?.send([message['id'], response]);
        }
      } else {
        result.complete(message is String ? jsonDecode(message) : null);
      }
    });
    Future<void> start() async {
      try {
        worker = await Isolate.spawn(
          _nuvioWorker,
          (port.sendPort, source, _runtimeFactory),
          onError: port.sendPort,
          onExit: port.sendPort,
        );
        if (stop.isCompleted) worker?.kill(priority: Isolate.immediate);
      } catch (_) {
        if (!result.isCompleted) result.complete(null);
      }
    }

    unawaited(start());
    try {
      return await Future.any([result.future, stop.future.then((_) => null)]);
    } finally {
      port.close();
      // Isolate.kill requests termination at a VM safepoint. A synchronous
      // native JavaScript call can defer that safepoint until it returns.
      worker?.kill(priority: Isolate.immediate);
    }
  }

  Future<Map<String, dynamic>?> _request(
    Map<String, dynamic> raw,
    Completer<void> stop,
  ) async {
    try {
      final url = _httpUrl(raw['url']);
      if (url == null) return null;
      final headers = _headers(raw['headers']);
      if (!headers.keys.any((name) => name.toLowerCase() == 'user-agent')) {
        headers['User-Agent'] = 'Mozilla/5.0';
      }
      final cancel = CancelToken();
      unawaited(stop.future.then((_) => cancel.cancel()));
      final response = await _fetch(
        NuvioHttpRequest(
          url: url,
          method: raw['method'] as String? ?? 'GET',
          headers: headers,
          body: raw['body'] as String?,
          bodyBase64: raw['bodyBase64'] as String?,
          cancelToken: cancel,
          followRedirects: raw['followRedirects'] != false,
        ),
      );
      final encoded = response.bodyBase64;
      if (encoded == null
          ? utf8.encode(response.body).length > _maxBytes
          : encoded.length > ((_maxBytes + 2) ~/ 3) * 4) {
        return null;
      }
      return {
        'status': response.status,
        'statusText': response.statusText,
        'url': response.url,
        'body': response.body,
        'bodyBase64': ?encoded,
        'headers': response.headers,
      };
    } catch (_) {
      return null;
    }
  }

  void dispose() {
    _disposed = true;
    for (final run in _runs) {
      if (!run.isCompleted) run.complete();
    }
  }
}

typedef _Fetch = Future<Map<String, dynamic>?> Function(Map<String, dynamic>);

Future<void> _nuvioWorker(
  (SendPort, List<String>, JavascriptRuntime Function()) args,
) async {
  final (host, source, factory) = args;
  final port = ReceivePort();
  final pending = <int, Completer<Map<String, dynamic>?>>{};
  host.send(port.sendPort);
  port.listen((message) {
    final reply = message as List;
    pending.remove(reply.first)?.complete(reply.last as Map<String, dynamic>?);
  });
  try {
    final result = await _pump(source, factory, (request) {
      final completer = Completer<Map<String, dynamic>?>();
      pending[request['id'] as int] = completer;
      host.send(request);
      return completer.future;
    }, Completer<void>());
    host.send(jsonEncode(result));
  } catch (_) {
    host.send('null');
  } finally {
    port.close();
  }
}

Future<Object?> _pump(
  List<String> source,
  JavascriptRuntime Function() factory,
  _Fetch fetch,
  Completer<void> stop,
) async {
  final runtime = factory();
  final replies = <(int, Map<String, dynamic>?)>[];
  var done = false;
  try {
    for (final js in source) {
      if (runtime.evaluate(js).isError) return null;
    }
    while (!stop.isCompleted) {
      for (final (id, body) in replies) {
        runtime.evaluate('__nuvioReply($id,${jsonEncode(body)});');
      }
      replies.clear();
      runtime.executePendingJob();
      final result = runtime.evaluate('__nuvioResult()');
      if (result.isError) return null;
      if (result.stringResult != 'pending') {
        final raw = result.stringResult;
        return utf8.encode(raw).length <= _maxBytes ? jsonDecode(raw) : null;
      }
      final next = runtime.evaluate('__nuvioPoll()');
      if (next.isError) return null;
      for (final raw in jsonDecode(next.stringResult) as List) {
        if (stop.isCompleted) return null;
        final req = raw as Map<String, dynamic>;
        unawaited(
          fetch(req).then((response) {
            if (!done && !stop.isCompleted) {
              replies.add((req['id'] as int, response));
            }
          }),
        );
      }
      await Future.any([Future<void>.delayed(_pumpInterval), stop.future]);
    }
    return null;
  } finally {
    done = true;
    runtime.dispose();
  }
}

String? _cleanString(Object? value) =>
    value is String && value.trim().isNotEmpty && !value.contains('[object')
    ? value.trim()
    : null;

String? _httpUrl(Object? value) {
  final url = _cleanString(value);
  final uri = url == null ? null : Uri.tryParse(url);
  return uri != null &&
          (uri.scheme == 'http' || uri.scheme == 'https') &&
          uri.host.isNotEmpty &&
          uri.userInfo.isEmpty
      ? url
      : null;
}

Map<String, String> _headers(Object? value) {
  if (value is! Map) return {};
  return {
    for (final entry in value.entries)
      if (_cleanString(entry.key) case final String key)
        if (_cleanString(entry.value) case final String text) key: text,
  };
}

List<NuvioStream> parseNuvioStreams(Object? decoded) {
  if (decoded is! List) return [];
  final streams = <NuvioStream>[];
  for (final item in decoded.whereType<Map>()) {
    final raw = item['url'];
    final url = _httpUrl(raw is Map ? raw['url'] : raw);
    if (url == null) continue;
    final headers = _headers(item['headers'])
      ..removeWhere((key, _) => key.toLowerCase() == 'range');
    final subs = item['subtitles'];
    streams.add(
      NuvioStream(
        url: url,
        title: _cleanString(item['title']) ?? _cleanString(item['name']) ?? '',
        quality: _cleanString(item['quality']),
        size: _cleanString(item['size']),
        language: _cleanString(item['language']),
        provider: _cleanString(item['provider']),
        headers: headers.isEmpty ? null : headers,
        subtitles: [
          if (subs is List)
            for (final sub in subs.whereType<Map>())
              if (_httpUrl(sub['url']) case final String url)
                NuvioSubtitle(
                  url: url,
                  language: _cleanString(sub['language']) ?? '',
                  name: _cleanString(sub['name']),
                ),
        ],
      ),
    );
  }
  return streams;
}
