import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_js/flutter_js.dart';

import 'nuvio_models.dart';

/// HTTP request descriptor pushed from JS `fetch()` / `axios()` onto the outbox.
class NuvioHttpRequest {
  const NuvioHttpRequest({
    required this.id,
    required this.url,
    required this.method,
    required this.headers,
    this.body,
    this.followRedirects = true,
  });

  final int id;
  final String url;
  final String method;
  final Map<String, String> headers;
  final String? body;
  final bool followRedirects;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'url': url,
    'method': method,
    'headers': headers,
    'body': body,
    'followRedirects': followRedirects,
  };

  factory NuvioHttpRequest.fromMap(Map<String, dynamic> m) {
    final rawHeaders = m['headers'];
    final headers = <String, String>{};
    if (rawHeaders is Map) {
      rawHeaders.forEach((k, v) {
        if (k != null && v != null) {
          headers[k.toString()] = v.toString();
        }
      });
    }
    return NuvioHttpRequest(
      id: (m['id'] as num).toInt(),
      url: (m['url'] ?? '').toString(),
      method: (m['method'] ?? 'GET').toString().toUpperCase(),
      headers: headers,
      body: m['body']?.toString(),
      followRedirects: m['followRedirects'] != false,
    );
  }
}

/// HTTP response payload returned back into JS `__nuvioResolveHttp`.
class NuvioHttpResponse {
  const NuvioHttpResponse({
    required this.status,
    required this.url,
    required this.body,
    this.statusText = '',
    this.redirected = false,
    this.headers = const {},
  });

  final int status;
  final String statusText;
  final String url;
  final bool redirected;
  final Map<String, String> headers;
  final String body;

  String toPayloadJson() => jsonEncode(<String, dynamic>{
    'status': status,
    'statusText': statusText,
    'url': url,
    'redirected': redirected,
    'headers': headers,
    'body': body,
  });
}

typedef NuvioHttpHandler = Future<NuvioHttpResponse> Function(
  NuvioHttpRequest request,
  CancelToken? cancelToken,
);

class _AsyncSemaphore {
  _AsyncSemaphore(int Function() maxConcurrent)
    : _maxConcurrent = maxConcurrent;

  final int Function() _maxConcurrent;
  int _active = 0;
  final List<Completer<void>> _waiters = [];

  int get _limit {
    final v = _maxConcurrent();
    return v < 1 ? 1 : v;
  }

  Future<T> run<T>(Future<T> Function() fn, {CancelToken? cancelToken}) async {
    if (cancelToken?.isCancelled ?? false) {
      throw _NuvioCancelledException();
    }
    if (_active >= _limit) {
      final waiter = Completer<void>();
      _waiters.add(waiter);
      if (cancelToken != null) {
        unawaited(
          cancelToken.whenCancel.then((_) {
            if (!waiter.isCompleted) {
              _waiters.remove(waiter);
              waiter.completeError(_NuvioCancelledException());
            }
          }),
        );
      }
      await waiter.future;
    }
    if (cancelToken?.isCancelled ?? false) {
      _releaseNext();
      throw _NuvioCancelledException();
    }
    _active++;
    try {
      return await fn();
    } finally {
      _active--;
      _releaseNext();
    }
  }

  void _releaseNext() {
    if (_active >= _limit) return;
    while (_waiters.isNotEmpty) {
      final next = _waiters.removeAt(0);
      if (!next.isCompleted) {
        next.complete();
        return;
      }
    }
  }
}

class _NuvioCancelledException implements Exception {}

/// Executes Nuvio JavaScript scrapers inside isolated `flutter_js` runtimes
/// with per-scraper timeouts, HTTP outbox bridging, console capture, and strict
/// exception containment.
class NuvioRuntime {
  NuvioRuntime({
    Dio? dio,
    NuvioHttpHandler? httpHandler,
    Future<String> Function(String assetPath)? assetLoader,
    JavascriptRuntime Function()? runtimeFactory,
    this.defaultTimeout = const Duration(seconds: 12),
    int maxConcurrentRuns = 3,
    int Function()? maxConcurrentProvider,
    bool? useBackgroundIsolate,
  }) : _dio = dio ?? Dio(),
       _httpHandler = httpHandler,
       _assetLoader = assetLoader ?? rootBundle.loadString,
       _runtimeFactory = runtimeFactory,
       _useBackgroundIsolate = useBackgroundIsolate,
       _semaphore = _AsyncSemaphore(
         maxConcurrentProvider ?? () => maxConcurrentRuns,
       );

  static const String cheerioAssetPath = 'assets/js/lnreader_cheerio.js';
  static const String harnessAssetPath = 'assets/js/nuvio_harness.js';

  final Dio _dio;
  final NuvioHttpHandler? _httpHandler;
  final Future<String> Function(String assetPath) _assetLoader;
  final JavascriptRuntime Function()? _runtimeFactory;
  final Duration defaultTimeout;
  final bool? _useBackgroundIsolate;
  final _AsyncSemaphore _semaphore;

  String? _cachedCheerioJs;
  String? _cachedHarnessJs;

  Future<(String, String)> _loadBundles() async {
    _cachedCheerioJs ??= await _assetLoader(cheerioAssetPath);
    _cachedHarnessJs ??= await _assetLoader(harnessAssetPath);
    return (_cachedCheerioJs!, _cachedHarnessJs!);
  }

  bool get _shouldUseIsolate {
    if (_runtimeFactory != null || _httpHandler != null) return false;
    return _useBackgroundIsolate ?? Platform.isAndroid;
  }

  /// Executes [scriptCode] in a fresh isolated JS context and never throws.
  Future<NuvioExecutionResult> execute({
    required String scriptCode,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    Duration? timeout,
    CancelToken? cancelToken,
  }) async {
    final sw = Stopwatch()..start();
    final effectiveTimeout = timeout ?? defaultTimeout;
    final normalizedType = normalizeNuvioMediaType(mediaType);

    final runCancel = CancelToken();
    if (cancelToken != null) {
      if (cancelToken.isCancelled) {
        return NuvioExecutionResult(
          rawStreams: const [],
          elapsed: sw.elapsed,
          cancelled: true,
          error: 'Cancelled',
        );
      }
      unawaited(
        cancelToken.whenCancel.then((_) {
          if (!runCancel.isCancelled) runCancel.cancel('cancelled');
        }),
      );
    }

    try {
      return await _semaphore.run(() async {
        final (cheerioJs, harnessJs) = await _loadBundles();
        if (runCancel.isCancelled) {
          return NuvioExecutionResult(
            rawStreams: const [],
            elapsed: sw.elapsed,
            cancelled: true,
            error: 'Cancelled',
          );
        }

        if (_shouldUseIsolate) {
          return _executeInIsolate(
            cheerioJs: cheerioJs,
            harnessJs: harnessJs,
            scriptCode: scriptCode,
            tmdbId: tmdbId,
            mediaType: normalizedType,
            season: season,
            episode: episode,
            timeout: effectiveTimeout,
            cancelToken: runCancel,
            stopwatch: sw,
          );
        }

        return _executeInProcess(
          cheerioJs: cheerioJs,
          harnessJs: harnessJs,
          scriptCode: scriptCode,
          tmdbId: tmdbId,
          mediaType: normalizedType,
          season: season,
          episode: episode,
          timeout: effectiveTimeout,
          cancelToken: runCancel,
          stopwatch: sw,
        );
      }, cancelToken: runCancel);
    } on _NuvioCancelledException {
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: sw.elapsed,
        cancelled: true,
        error: 'Cancelled',
      );
    } catch (e) {
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: sw.elapsed,
        error: e.toString(),
      );
    } finally {
      if (!runCancel.isCancelled) {
        runCancel.cancel('completed');
      }
    }
  }

  Future<NuvioExecutionResult> _executeInProcess({
    required String cheerioJs,
    required String harnessJs,
    required String scriptCode,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required Duration timeout,
    required CancelToken? cancelToken,
    required Stopwatch stopwatch,
  }) async {
    final rt = (_runtimeFactory ?? () => getJavascriptRuntime(xhr: false))();
    try {
      return await _runDriverLoop(
        rt: rt,
        cheerioJs: cheerioJs,
        harnessJs: harnessJs,
        scriptCode: scriptCode,
        tmdbId: tmdbId,
        mediaType: mediaType,
        season: season,
        episode: episode,
        timeout: timeout,
        stopwatch: stopwatch,
        isCancelled: () => cancelToken?.isCancelled ?? false,
        cancelNotifier: cancelToken?.whenCancel,
        onHttp: (req) => _performHttp(req, cancelToken, timeout),
      );
    } finally {
      try {
        rt.dispose();
      } catch (_) {}
    }
  }

  Future<NuvioExecutionResult> _executeInIsolate({
    required String cheerioJs,
    required String harnessJs,
    required String scriptCode,
    required String tmdbId,
    required String mediaType,
    int? season,
    int? episode,
    required Duration timeout,
    required CancelToken? cancelToken,
    required Stopwatch stopwatch,
  }) async {
    final receivePort = ReceivePort();
    Isolate? isolate;
    SendPort? workerCmdPort;
    final doneCompleter = Completer<NuvioExecutionResult>();
    final latestLogs = <NuvioLogEntry>[];
    var finished = false;

    void finish(NuvioExecutionResult result) {
      if (finished) return;
      finished = true;
      if (!doneCompleter.isCompleted) {
        doneCompleter.complete(result);
      }
      receivePort.close();
    }

    receivePort.listen((dynamic message) {
      if (message is! Map) return;
      final type = message['type'];
      if (type == 'ready') {
        workerCmdPort = message['sendPort'] as SendPort?;
        return;
      }
      if (type == 'http') {
        final reqMap = Map<String, dynamic>.from(message['request'] as Map);
        final req = NuvioHttpRequest.fromMap(reqMap);
        unawaited(
          _performHttp(req, cancelToken, timeout)
              .then((resp) {
                workerCmdPort?.send(<String, dynamic>{
                  'type': 'httpResult',
                  'id': req.id,
                  'ok': true,
                  'payload': resp.toPayloadJson(),
                });
              })
              .catchError((Object err) {
                workerCmdPort?.send(<String, dynamic>{
                  'type': 'httpResult',
                  'id': req.id,
                  'ok': false,
                  'error': err.toString(),
                });
              }),
        );
        return;
      }
      if (type == 'logs') {
        final rawLogs = message['logs'];
        if (rawLogs is List) {
          for (final l in rawLogs) {
            if (l is Map) {
              latestLogs.add(
                NuvioLogEntry.fromMap(Map<String, dynamic>.from(l)),
              );
            }
          }
        }
        return;
      }
      if (type == 'done') {
        final rawStreams = (message['streams'] as List? ?? const [])
            .whereType<Map>()
            .map((m) => Map<String, dynamic>.from(m))
            .toList();
        final logs = (message['logs'] as List? ?? const [])
            .whereType<Map>()
            .map((m) => NuvioLogEntry.fromMap(Map<String, dynamic>.from(m)))
            .toList();
        finish(
          NuvioExecutionResult(
            rawStreams: rawStreams,
            elapsed: stopwatch.elapsed,
            logs: logs.isNotEmpty ? logs : latestLogs,
            error: message['error'] as String?,
            timedOut: message['timedOut'] == true,
            cancelled: message['cancelled'] == true,
          ),
        );
      }
    });

    try {
      isolate = await Isolate.spawn(_nuvioIsolateEntry, <String, dynamic>{
        'replyPort': receivePort.sendPort,
        'cheerioJs': cheerioJs,
        'harnessJs': harnessJs,
        'scriptCode': scriptCode,
        'tmdbId': tmdbId,
        'mediaType': mediaType,
        'season': season,
        'episode': episode,
        'timeoutMs': timeout.inMilliseconds,
      });

      if (cancelToken != null) {
        unawaited(
          cancelToken.whenCancel.then((_) {
            workerCmdPort?.send(const <String, dynamic>{'type': 'abort'});
            finish(
              NuvioExecutionResult(
                rawStreams: const [],
                elapsed: stopwatch.elapsed,
                logs: latestLogs,
                cancelled: true,
                error: 'Cancelled',
              ),
            );
          }),
        );
      }

      final timer = Timer(timeout + const Duration(milliseconds: 250), () {
        workerCmdPort?.send(const <String, dynamic>{'type': 'abort'});
        finish(
          NuvioExecutionResult(
            rawStreams: const [],
            elapsed: stopwatch.elapsed,
            logs: latestLogs,
            timedOut: true,
            error: 'Timed out after ${timeout.inSeconds}s',
          ),
        );
      });

      final result = await doneCompleter.future;
      timer.cancel();
      return result;
    } catch (e) {
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: stopwatch.elapsed,
        logs: latestLogs,
        error: e.toString(),
      );
    } finally {
      receivePort.close();
      isolate?.kill(priority: Isolate.immediate);
    }
  }

  Future<NuvioHttpResponse> _performHttp(
    NuvioHttpRequest req,
    CancelToken? cancelToken,
    Duration timeout,
  ) async {
    final custom = _httpHandler;
    if (custom != null) {
      return custom(req, cancelToken);
    }
    final perReqTimeout = timeout;
    final options = Options(
      method: req.method,
      headers: req.headers,
      responseType: ResponseType.plain,
      followRedirects: req.followRedirects,
      maxRedirects: req.followRedirects ? 5 : 0,
      validateStatus: (_) => true,
      receiveTimeout: perReqTimeout,
      sendTimeout: perReqTimeout,
    );
    final resp = await _dio.request<String>(
      req.url,
      data: req.body,
      options: options,
      cancelToken: cancelToken,
    );
    final flatHeaders = <String, String>{};
    resp.headers.map.forEach((key, values) {
      if (values.isNotEmpty) {
        flatHeaders[key.toLowerCase()] = values.join(', ');
      }
    });
    final realUrl = resp.realUri.toString();
    return NuvioHttpResponse(
      status: resp.statusCode ?? 0,
      statusText: resp.statusMessage ?? '',
      url: realUrl.isNotEmpty ? realUrl : req.url,
      redirected:
          resp.redirects.isNotEmpty ||
          (realUrl.isNotEmpty && realUrl != req.url),
      headers: flatHeaders,
      body: resp.data ?? '',
    );
  }
}

void _nuvioIsolateEntry(Map<String, dynamic> args) {
  final replyPort = args['replyPort'] as SendPort;
  final cmdPort = ReceivePort();
  replyPort.send(<String, dynamic>{
    'type': 'ready',
    'sendPort': cmdPort.sendPort,
  });

  final pendingHttp = <int, Completer<String>>{};
  var aborted = false;

  cmdPort.listen((dynamic message) {
    if (message is! Map) return;
    final type = message['type'];
    if (type == 'abort') {
      aborted = true;
      for (final c in pendingHttp.values) {
        if (!c.isCompleted) c.completeError('Aborted');
      }
      pendingHttp.clear();
      return;
    }
    if (type == 'httpResult') {
      final id = (message['id'] as num).toInt();
      final completer = pendingHttp.remove(id);
      if (completer == null || completer.isCompleted) return;
      if (message['ok'] == true) {
        completer.complete(message['payload'] as String);
      } else {
        completer.completeError((message['error'] ?? 'HTTP error').toString());
      }
    }
  });

  final rt = getJavascriptRuntime(xhr: false);
  final sw = Stopwatch()..start();
  unawaited(
    _runDriverLoop(
          rt: rt,
          cheerioJs: args['cheerioJs'] as String,
          harnessJs: args['harnessJs'] as String,
          scriptCode: args['scriptCode'] as String,
          tmdbId: args['tmdbId'] as String,
          mediaType: args['mediaType'] as String,
          season: args['season'] as int?,
          episode: args['episode'] as int?,
          timeout: Duration(milliseconds: args['timeoutMs'] as int),
          stopwatch: sw,
          isCancelled: () => aborted,
          cancelNotifier: null,
          onHttp: (req) {
            final c = Completer<String>();
            pendingHttp[req.id] = c;
            replyPort.send(<String, dynamic>{
              'type': 'http',
              'request': req.toMap(),
            });
            return c.future;
          },
          onLogsFlushed: (logs) {
            if (logs.isEmpty) return;
            replyPort.send(<String, dynamic>{
              'type': 'logs',
              'logs': logs
                  .map(
                    (l) => <String, dynamic>{
                      'level': l.level,
                      'ts': l.timestampMs,
                      'message': l.message,
                    },
                  )
                  .toList(),
            });
          },
        )
        .then((res) {
          replyPort.send(<String, dynamic>{
            'type': 'done',
            'streams': res.rawStreams,
            'logs': res.logs
                .map(
                  (l) => <String, dynamic>{
                    'level': l.level,
                    'ts': l.timestampMs,
                    'message': l.message,
                  },
                )
                .toList(),
            'error': res.error,
            'timedOut': res.timedOut,
            'cancelled': res.cancelled,
          });
        })
        .whenComplete(() {
          try {
            rt.dispose();
          } catch (_) {}
          cmdPort.close();
        }),
  );
}

class _DriverEvent {
  _DriverEvent.httpOk(this.id, this.payload) : kind = 'http', error = null;
  _DriverEvent.httpErr(this.id, this.error) : kind = 'http', payload = null;
  _DriverEvent.timer(this.id) : kind = 'timer', payload = null, error = null;

  final String kind;
  final int id;
  final String? payload;
  final String? error;
}

Future<NuvioExecutionResult> _runDriverLoop({
  required JavascriptRuntime rt,
  required String cheerioJs,
  required String harnessJs,
  required String scriptCode,
  required String tmdbId,
  required String mediaType,
  int? season,
  int? episode,
  required Duration timeout,
  required Stopwatch stopwatch,
  required bool Function() isCancelled,
  required Future<dynamic>? cancelNotifier,
  required Future<dynamic> Function(NuvioHttpRequest req) onHttp,
  void Function(List<NuvioLogEntry>)? onLogsFlushed,
}) async {
  final capturedLogs = <NuvioLogEntry>[];

  void drainLogs() {
    try {
      final raw = rt.evaluate('globalThis.__nuvioDrainLogs()').stringResult;
      if (raw.isEmpty || raw == '[]') return;
      final list = jsonDecode(raw);
      if (list is List) {
        final batch = <NuvioLogEntry>[];
        for (final item in list) {
          if (item is Map) {
            final entry = NuvioLogEntry.fromMap(
              Map<String, dynamic>.from(item),
            );
            capturedLogs.add(entry);
            batch.add(entry);
          }
        }
        onLogsFlushed?.call(batch);
      }
    } catch (_) {}
  }

  // Evaluate bundled cheerio + Nuvio harness.
  final cheerioRes = rt.evaluate(cheerioJs);
  if (cheerioRes.isError) {
    return NuvioExecutionResult(
      rawStreams: const [],
      elapsed: stopwatch.elapsed,
      error: 'JS runtime cheerio init failed: ${cheerioRes.stringResult}',
    );
  }
  final harnessRes = rt.evaluate(harnessJs);
  if (harnessRes.isError) {
    return NuvioExecutionResult(
      rawStreams: const [],
      elapsed: stopwatch.elapsed,
      error: 'JS runtime harness init failed: ${harnessRes.stringResult}',
    );
  }

  // Load scraper module safely.
  final loadRes = rt.evaluate(
    'globalThis.__nuvioLoadModule(${jsonEncode(scriptCode)})',
  );
  drainLogs();
  if (loadRes.isError || loadRes.stringResult != 'ok') {
    return NuvioExecutionResult(
      rawStreams: const [],
      elapsed: stopwatch.elapsed,
      logs: capturedLogs,
      error: loadRes.stringResult.isEmpty
          ? 'Failed to load scraper JS'
          : loadRes.stringResult,
    );
  }

  final invokeRes = rt.evaluate(
    'globalThis.__nuvioInvoke('
    '${jsonEncode(tmdbId)},'
    '${jsonEncode(mediaType)},'
    '${jsonEncode(season)},'
    '${jsonEncode(episode)})',
  );
  drainLogs();
  if (invokeRes.isError) {
    return NuvioExecutionResult(
      rawStreams: const [],
      elapsed: stopwatch.elapsed,
      logs: capturedLogs,
      error: invokeRes.stringResult,
    );
  }

  final deadline = DateTime.now().add(timeout);
  final completedEvents = <_DriverEvent>[];
  final inFlightIds = <int>{};
  Completer<void>? wakeCompleter;

  void wake() {
    final c = wakeCompleter;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
  }

  if (cancelNotifier != null) {
    unawaited(cancelNotifier.then((_) => wake()));
  }

  Map<String, dynamic>? pollState() {
    final raw = rt.evaluate('globalThis.__nuvioPollResult()').stringResult;
    if (raw.isEmpty) return null;
    final decoded = jsonDecode(raw);
    return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
  }

  while (true) {
    if (isCancelled()) {
      drainLogs();
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: stopwatch.elapsed,
        logs: capturedLogs,
        cancelled: true,
        error: 'Cancelled',
      );
    }

    // Apply any finished HTTP or timer callbacks before pumping jobs.
    if (completedEvents.isNotEmpty) {
      final batch = List<_DriverEvent>.from(completedEvents);
      completedEvents.clear();
      for (final ev in batch) {
        if (ev.kind == 'http') {
          if (ev.error != null) {
            rt.evaluate(
              'globalThis.__nuvioRejectHttp(${ev.id}, ${jsonEncode(ev.error!)})',
            );
          } else {
            rt.evaluate(
              'globalThis.__nuvioResolveHttp(${ev.id}, ${jsonEncode(ev.payload!)})',
            );
          }
        } else if (ev.kind == 'timer') {
          rt.evaluate('globalThis.__nuvioResolveTimer(${ev.id})');
        }
      }
    }

    // Pump microtasks safely.
    for (var i = 0; i < 32; i++) {
      rt.executePendingJob();
    }
    drainLogs();

    final state = pollState();
    if (state != null && state['done'] == true) {
      drainLogs();
      if (state['ok'] == true) {
        final streamsRaw = state['streamsJson'] as String? ?? '[]';
        final list = jsonDecode(streamsRaw);
        final rawStreams = list is List
            ? list
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList()
            : const <Map<String, dynamic>>[];
        return NuvioExecutionResult(
          rawStreams: rawStreams,
          elapsed: stopwatch.elapsed,
          logs: capturedLogs,
        );
      }
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: stopwatch.elapsed,
        logs: capturedLogs,
        error: (state['error'] ?? 'Plugin execution failed').toString(),
      );
    }

    // Drain outbox HTTP/timer requests and dispatch them asynchronously.
    var dispatchedAny = false;
    final outboxRaw = rt
        .evaluate('globalThis.__nuvioDrainOutbox()')
        .stringResult;
    if (outboxRaw.isNotEmpty && outboxRaw != '[]') {
      final outbox = jsonDecode(outboxRaw);
      if (outbox is List && outbox.isNotEmpty) {
        dispatchedAny = true;
        for (final item in outbox) {
          if (item is! Map) continue;
          final m = Map<String, dynamic>.from(item);
          final kind = m['kind']?.toString();
          final id = (m['id'] as num?)?.toInt();
          if (id == null) continue;
          if (kind == 'http') {
            final req = NuvioHttpRequest.fromMap(m);
            inFlightIds.add(id);
            unawaited(
              Future<dynamic>.sync(() => onHttp(req))
                  .then((result) {
                    inFlightIds.remove(id);
                    final payload = result is NuvioHttpResponse
                        ? result.toPayloadJson()
                        : result.toString();
                    completedEvents.add(_DriverEvent.httpOk(id, payload));
                    wake();
                  })
                  .catchError((Object err) {
                    inFlightIds.remove(id);
                    completedEvents.add(
                      _DriverEvent.httpErr(id, err.toString()),
                    );
                    wake();
                  }),
            );
          } else if (kind == 'timer') {
            final delayMs = (m['delayMs'] as num?)?.toInt() ?? 0;
            inFlightIds.add(id);
            unawaited(
              Future<void>.delayed(Duration(milliseconds: delayMs)).then((_) {
                inFlightIds.remove(id);
                completedEvents.add(_DriverEvent.timer(id));
                wake();
              }),
            );
          }
        }
      }
    }

    final remaining = deadline.difference(DateTime.now());
    if (remaining <= Duration.zero) {
      drainLogs();
      return NuvioExecutionResult(
        rawStreams: const [],
        elapsed: stopwatch.elapsed,
        logs: capturedLogs,
        timedOut: true,
        error: 'Timed out after ${timeout.inSeconds}s',
      );
    }

    if (completedEvents.isNotEmpty) {
      continue;
    }

    if (dispatchedAny || inFlightIds.isNotEmpty) {
      wakeCompleter = Completer<void>();
      await Future.any([wakeCompleter.future, Future<void>.delayed(remaining)]);
      wakeCompleter = null;
    } else {
      // Microtasks didn't finish synchronously and nothing was queued on outbox;
      // yield briefly until remaining timeout in case of an unresolved Promise.
      final step = remaining < const Duration(milliseconds: 10)
          ? remaining
          : const Duration(milliseconds: 10);
      await Future<void>.delayed(step);
    }
  }
}
