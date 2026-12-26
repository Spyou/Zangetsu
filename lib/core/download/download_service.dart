import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:crypto/crypto.dart';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:path_provider/path_provider.dart';

import '../models/video_source.dart';
import '../platform/apple_tv.dart';
import 'download_prefs.dart';
import 'download_record.dart';
import 'download_subtitles.dart';
import 'hls_download_journal.dart';
import 'hls_downloader.dart';
import 'video_destination.dart';

/// Foreground-service host for HLS downloads so they continue with the app
/// backgrounded, screen off, or swiped away (Android). The UI isolate resolves
/// the m3u8 + headers and hands a job here; this isolate fetches/decrypts/
/// concatenates the segments, moves the file to public Downloads, and reports
/// progress back via [FlutterBackgroundService]. Completions are also written as
/// small result files so the UI can reconcile work finished while it was killed.
class DownloadService {
  static final FlutterBackgroundService _service = FlutterBackgroundService();
  static final instance = DownloadService._();

  DownloadService._();

  static const _android = MethodChannel('zangetsu/hls_service');
  static const _worker = MethodChannel('zangetsu/hls_worker');
  static const _iosHls = MethodChannel('zangetsu/ios_hls');
  static Directory? _workerDocuments;
  static Future<Directory> _documents() async =>
      _workerDocuments ?? await getApplicationDocumentsDirectory();
  final _events = StreamController<Map<Object?, Object?>>.broadcast();

  Stream<Map<String, dynamic>?> on(String method) => Platform.isAndroid
      ? _events.stream
            .where((event) => event['method'] == method)
            .map(_eventData)
      : _service.on(method);

  Future<bool> isRunning() async => Platform.isAndroid
      ? await _android.invokeMethod<bool>('running') ?? false
      : _service.isRunning();

  Future<bool> startService() async => Platform.isAndroid
      ? await _android.invokeMethod<bool>('start') ?? false
      : _service.startService();

  void invoke(String method, [Map<String, dynamic>? data]) {
    if (Platform.isAndroid) {
      unawaited(
        _android.invokeMethod<void>('command', {
          'method': method,
          'data': data,
        }),
      );
    } else {
      _service.invoke(method, data);
      if (Platform.isIOS && (method == 'cancel' || method == 'pause')) {
        unawaited(_controlIosTransfer(method, data?['id'] as String?));
      }
    }
  }

  static Future<({bool supported, bool enabled})> liveUpdates() async {
    if (!Platform.isAndroid) return (supported: false, enabled: false);
    try {
      final state = await _android.invokeMapMethod<String, bool>('liveUpdates');
      return (
        supported: state?['supported'] == true,
        enabled: state?['enabled'] == true,
      );
    } on MissingPluginException {
      return (supported: false, enabled: false);
    }
  }

  static Future<void> setLiveUpdates(bool enabled) =>
      _android.invokeMethod<void>('setLiveUpdates', enabled);

  static Future<void> openPromotionSettings() async {
    await _android.invokeMethod<bool>('promotionSettings');
  }

  static Future<bool> consumeOpenDownloads() async {
    if (!Platform.isAndroid) return false;
    return await _android.invokeMethod<bool>('consumeOpen') ?? false;
  }

  static void observe(Map<String, dynamic> data) {
    if (!Platform.isAndroid) return;
    unawaited(_android.invokeMethod<void>('observe', data));
  }

  static const String channelId = 'zangetsu_downloads';
  static const String sharedDir = 'Zangetsu';
  static const String resultsDirName = '.results';

  /// Configure the service once at app start (does not start it).
  ///
  /// No-op on Apple TV / any platform without a registered background-service
  /// plugin — tvOS has none, and [FlutterBackgroundServicePlatform.instance]
  /// throws a string if nothing registered.
  static Future<void> initialize() async {
    if (isAppleTv) return;
    if (Platform.isAndroid) {
      _android.setMethodCallHandler((call) async {
        if (call.method == 'event') {
          instance._events.add(call.arguments as Map<Object?, Object?>);
        } else if (call.method == 'openDownloads') {
          instance._events.add({'method': 'openDownloads'});
        }
      });
      return;
    }
    try {
      await _service.configure(
        androidConfiguration: AndroidConfiguration(
          onStart: downloadServiceOnStart,
          autoStart: false,
          isForegroundMode: true,
          autoStartOnBoot: false,
          // Leave notificationChannelId null so the plugin creates + uses its own
          // default channel (it only auto-creates one when this is null).
          initialNotificationTitle: 'Zangetsu',
          initialNotificationContent: 'Preparing downloads…',
          foregroundServiceTypes: [AndroidForegroundType.dataSync],
        ),
        iosConfiguration: IosConfiguration(
          autoStart: false,
          onForeground: downloadServiceOnStart,
          onBackground: _iosOnBackground,
        ),
      );
    } catch (_) {
      // Unsupported platform (tvOS, desktop, tests) — downloads stay UI-bound.
    }
  }

  /// Directory where the background isolate drops completion markers.
  static Future<Directory> resultsDir() async {
    final docs = await DownloadService._documents();
    return Directory('${docs.path}/$sharedDir/$resultsDirName');
  }

  static Future<DownloadJournal> directJournal() async {
    final docs = await DownloadService._documents();
    return DownloadJournal(Directory('${docs.path}/$sharedDir/.direct-jobs'));
  }

  /// Private job journal shared by the UI isolate and the background service.
  static Future<HlsDownloadJournal> jobJournal() async {
    final docs = await DownloadService._documents();
    return HlsDownloadJournal(Directory('${docs.path}/$sharedDir/.jobs'));
  }
}

@pragma('vm:entry-point')
bool _iosOnBackground(ServiceInstance service) => true;

/// Background-isolate entry point. Must be top-level + vm:entry-point.
@pragma('vm:entry-point')
void downloadServiceOnStart(ServiceInstance service) {
  DartPluginRegistrant.ensureInitialized();
  unawaited(
    _runDownloadWorker(
      on: service.on,
      emit: service.invoke,
      stop: service.stopSelf,
    ),
  );
}

Map<String, dynamic>? _eventData(Map<Object?, Object?> event) {
  final data = event['data'];
  return data is Map ? Map<String, dynamic>.from(data) : null;
}

@pragma('vm:entry-point')
void androidHlsWorker(List<String> arguments) {
  WidgetsFlutterBinding.ensureInitialized();
  DownloadService._workerDocuments = Directory(arguments.single);
  final commands = StreamController<Map<Object?, Object?>>.broadcast();
  DownloadService._worker.setMethodCallHandler((call) async {
    if (call.method == 'command') {
      commands.add(call.arguments as Map<Object?, Object?>);
    }
  });
  unawaited(
    _runDownloadWorker(
      on: (method) => commands.stream
          .where((event) => event['method'] == method)
          .map(_eventData),
      emit: (method, data) {
        unawaited(
          DownloadService._worker.invokeMethod<void>('event', {
            'method': method,
            'data': data,
          }),
        );
      },
      stop: () => DownloadService._worker.invokeMethod<void>('stop'),
      ready: () => DownloadService._worker.invokeMethod<void>('ready'),
    ),
  );
}

Future<void> _runDownloadWorker({
  required Stream<Map<String, dynamic>?> Function(String) on,
  required void Function(String, Map<String, dynamic>) emit,
  required FutureOr<void> Function() stop,
  Future<void> Function()? ready,
}) async {
  final dio = Dio(
    BaseOptions(
      headers: {'User-Agent': 'Mozilla/5.0 (Zangetsu) Chrome/120.0'},
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );
  final hls = HlsDownloader(dio);
  final queue = <Map<String, dynamic>>[];
  final canceled = <String>{};
  final paused = <String>{};
  late Future<void> Function() syncPending;
  final queuedIds = <String>{};
  final runningIds = <String>{};
  final journalFuture = DownloadService.jobJournal();
  // How many episodes download at once (from the user's setting; last job wins).
  var parallelLimit = 3;
  // Live worker count — [pump] tops it back up to [parallelLimit] as jobs arrive.
  var running = 0;
  var nativeActions = 0;
  var networkChange = Completer<void>();
  on('network').listen((data) {
    if (data?['online'] == true && !networkChange.isCompleted) {
      networkChange.complete();
    }
  });

  Future<bool> online() async {
    if (!Platform.isAndroid) return true;
    try {
      return await DownloadService._worker.invokeMethod<bool>('online') ?? true;
    } catch (_) {
      return true;
    }
  }

  // Download ONE HLS job end-to-end. Fully self-contained (its own output
  // sink + local state in [HlsDownloader]), so multiple runJob() calls are
  // safe to run concurrently.
  Future<void> runJob(Map<String, dynamic> job) async {
    final id = job['id'] as String;
    queuedIds.remove(id);
    runningIds.add(id);
    HlsDownloadJournal? journal;
    bool shouldStop() => canceled.contains(id) || paused.contains(id);
    try {
      journal = await journalFuture;
      final current = await journal.job(id);
      if (current == null ||
          current['paused'] == true ||
          current['failed'] == true)
        return;
      if (canceled.remove(id)) {
        await journal.remove(id);
        return;
      }

      final url = job['url'] as String;
      final headers = Map<String, String>.from(job['headers'] as Map? ?? {});
      final outputPath = job['outputPath'] as String;
      final quality = job['quality'] as String? ?? 'best';
      final sharedSubDir =
          job['sharedSubDir'] as String? ?? DownloadService.sharedDir;
      final connections = job['connections'] as int?;
      final subtitleStem = job['subtitleStem'] as String?;
      Future<List<OfflineSubtitle>> saveSubtitles() async {
        if (subtitleStem == null || shouldStop()) return const [];
        try {
          return await downloadSubtitles(
            dio: dio,
            directory: Directory('${File(outputPath).parent.path}/subs'),
            fileStem: subtitleStem,
            url: url,
            headers: headers,
            subtitles: [
              for (final raw
                  in (job['subtitles'] as List? ?? []).whereType<Map>())
                Subtitle.fromJson(Map<String, dynamic>.from(raw)),
            ],
            fromHls: true,
            canceled: shouldStop,
          );
        } catch (_) {
          return const [];
        }
      }

      emit('downloading', _notificationData(job));

      final useNativeIos =
          Platform.isIOS &&
          job['keepPrivate'] is bool &&
          job['customUri'] == null;
      var nativeIosCompleted = useNativeIos && await _attachIosTransfer(id);
      Future<List<OfflineSubtitle>>? subtitles;
      final progressClock = Stopwatch()..start();
      var lastProgressMs = 0;
      var previousNetworkBytes = 0;
      var networkBytes = 0;
      var verifiedBytes = 0;
      String? failReason;
      for (var attempt = 0; !nativeIosCompleted; attempt++) {
        if (shouldStop()) break;
        if (networkChange.isCompleted) networkChange = Completer<void>();
        final nextNetwork = networkChange.future;
        if (!await online()) {
          emit('waitingForNetwork', {'id': id});
          await nextNetwork;
          attempt--;
          continue;
        }
        verifiedBytes = 0;
        failReason = await hls.download(
          url: url,
          headers: headers,
          outputPath: outputPath,
          preferredQuality: quality,
          connections: connections,
          checkpointDirectory: journal.checkpoints(id),
          onSegmentBytes: (bytes, cached) {
            verifiedBytes += bytes;
            if (!cached) networkBytes += bytes;
          },
          nativeTransfer: useNativeIos
              ? (urls, fragmented) async {
                  final offline = await (subtitles ??= saveSubtitles());
                  if (shouldStop()) return false;
                  nativeIosCompleted = await _transferIos(
                    id: id,
                    urls: urls,
                    headers: headers,
                    output: outputPath,
                    connections: connections ?? 4,
                    fragmented: fragmented,
                    subtitleRecords: offline.map((sub) => sub.toMap()).toList(),
                  );
                  return nativeIosCompleted;
                }
              : null,
          onProgress: (p) {
            final now = progressClock.elapsedMilliseconds;
            final elapsed = now - lastProgressMs;
            if (p < 1 && elapsed < 1000) return;
            final speed = elapsed >= 500
                ? (networkBytes - previousNetworkBytes) * 1000 / elapsed
                : null;
            previousNetworkBytes = networkBytes;
            lastProgressMs = now;
            emit(p >= 1 ? 'finalizing' : 'progress', {
              'id': id,
              'progress': p,
              'bytes': verifiedBytes,
              if (speed != null && speed > 0) 'speed': speed,
            });
          },
          canceled: shouldStop,
        );
        if (failReason == null || shouldStop()) break;
        if (!await online()) {
          attempt--;
          continue;
        }
        if (attempt >= 2 ||
            !(failReason.startsWith('segment ') ||
                failReason == 'playlist unreachable' ||
                failReason == 'init segment fetch failed'))
          break;
        emit('retrying', {'id': id});
        await Future<void>.delayed(Duration(seconds: 2 << attempt));
      }

      if (canceled.remove(id)) {
        await journal.clearCheckpoints(id);
        emit('failed', {'id': id, 'canceled': true});
        return;
      }
      if (paused.contains(id) || await journal.job(id) == null) return;
      if (failReason != null) {
        await _writeResult(id, status: 'failed', error: failReason);
        await journal.save({...job, 'failed': true});
        emit('failed', {'id': id, 'error': failReason});
        return;
      }

      if (nativeIosCompleted) {
        final marker = File(
          '${(await DownloadService.resultsDir()).path}/$id.json',
        );
        if (await marker.exists()) {
          final result = jsonDecode(await marker.readAsString()) as Map;
          await journal.remove(id);
          await journal.clearCheckpoints(id);
          emit('done', Map<String, dynamic>.from(result));
        }
        return;
      }

      final savedSubtitles = await (subtitles ??= saveSubtitles());
      final subtitleRecords = savedSubtitles.map((s) => s.toMap()).toList();
      if (shouldStop() || await journal.job(id) == null) return;
      final customUri = job['customUri'] as String?;
      var path = outputPath;
      final nativeFinalization =
          Platform.isAndroid && job['keepPrivate'] is bool;
      if (nativeFinalization) {
        emit('finalizing', {'id': id});
        path = await _finalizeAndroid(
          outputPath,
          job,
          () => canceled.contains(id),
        );
        if (canceled.remove(id)) {
          await journal.clearCheckpoints(id);
          return;
        }
      }
      if (!await _writeResult(
        id,
        status: 'done',
        filePath: path,
        needsFinalize: !nativeFinalization,
        subtitles: subtitleRecords,
        customUri: customUri,
        sharedSubDir: sharedSubDir,
      )) {
        emit('retrying', {'id': id});
        return;
      }
      await journal.remove(id);
      await journal.clearCheckpoints(id);
      if (nativeFinalization && path != outputPath) {
        await _deleteIfPresent(File(outputPath));
        final remuxed =
            '${outputPath.substring(0, outputPath.lastIndexOf('.'))}.mp4';
        if (path != remuxed) await _deleteIfPresent(File(remuxed));
        await _deleteIfPresent(File('$outputPath.mediastore'));
        await _deleteIfPresent(File('$remuxed.mediastore'));
        await _deleteIfPresent(File('$outputPath$hlsAudioSuffix'));
      }
      emit('done', {
        'id': id,
        'filePath': path,
        'needsFinalize': !nativeFinalization,
        'subtitles': subtitleRecords,
        'customUri': customUri,
        'sharedSubDir': sharedSubDir,
      });
    } catch (_) {
      if (canceled.remove(id)) {
        await journal?.clearCheckpoints(id);
        emit('failed', {'id': id, 'canceled': true});
      } else if (!paused.contains(id)) {
        await _writeResult(
          id,
          status: 'failed',
          error: 'Background download stopped',
        );
        await journal?.remove(id);
        emit('failed', {'id': id, 'error': 'Background download stopped'});
      }
    } finally {
      runningIds.remove(id);
      if (paused.remove(id)) await syncPending();
    }
  }

  late void Function() pump;
  Future<void> runNext() async {
    await runJob(queue.removeAt(0));
    running--;
    pump();
    if (running == 0 &&
        queue.isEmpty &&
        queuedIds.isEmpty &&
        nativeActions == 0)
      await stop();
  }

  // Spawn workers until [parallelLimit] are live (or the queue empties). Called
  // on EVERY new job, so episodes queued one-by-one still fill all the parallel
  // slots — not just the first worker.
  pump = () {
    final limit = parallelLimit.clamp(1, DownloadPrefs.parallelMax);
    while (running < limit && queue.isNotEmpty) {
      running++;
      unawaited(runNext());
    }
  };

  Future<void> queueJob(Map<String, dynamic> job) async {
    final id = job['id'];
    if (id is! String ||
        id.isEmpty ||
        canceled.contains(id) ||
        paused.contains(id) ||
        job['paused'] == true ||
        job['failed'] == true ||
        queuedIds.contains(id) ||
        runningIds.contains(id)) {
      return;
    }
    queuedIds.add(id);
    try {
      final journal = await journalFuture;
      if (canceled.contains(id)) {
        queuedIds.remove(id);
        await journal.remove(id);
        return;
      }
      queue.add(job);
      emit('queued', _notificationData(job));
      pump();
    } catch (_) {
      queuedIds.remove(id);
      try {
        await (await journalFuture).remove(id);
      } catch (_) {}
      await _writeResult(
        id,
        status: 'failed',
        error: 'Could not queue download',
      );
      emit('failed', {'id': id, 'error': 'Could not queue download'});
    }
  }

  Future<void> restorePendingJobs() async {
    try {
      final journal = await journalFuture;
      final results = await DownloadService.resultsDir();
      for (final job in await journal.pending()) {
        final id = job['id'] as String;
        final marker = File('${results.path}/$id.json');
        if (await marker.exists()) {
          final result = jsonDecode(await marker.readAsString()) as Map;
          if (result['status'] == 'done') {
            await journal.remove(id);
            emit('done', Map<String, dynamic>.from(result));
            continue;
          }
        }
        if (job['parallel'] case final int limit) parallelLimit = limit;
        await queueJob(job);
      }
    } catch (_) {}
  }

  syncPending = restorePendingJobs;

  on('download').listen((data) async {
    if (data == null) return;
    final id = data['id'] as String?;
    if (id != null) canceled.remove(id);
    final p = data['parallel'];
    if (p is int) parallelLimit = p;
    await queueJob(data);
  });
  on('sync').listen((_) => unawaited(restorePendingJobs()));
  // Live setting change: raising the limit mid-batch starts queued episodes
  // right away (pump spawns the extra workers). Lowering it just stops NEW
  // workers spawning — running downloads are never interrupted.
  on('setParallel').listen((data) {
    final n = data?['n'];
    if (n is int) {
      parallelLimit = n;
      pump();
    }
  });
  on('pause').listen((data) {
    final id = data?['id'] as String?;
    if (id == null) return;
    if (runningIds.contains(id)) paused.add(id);
    queuedIds.remove(id);
    queue.removeWhere((job) => job['id'] == id);
    if (!networkChange.isCompleted) networkChange.complete();
  });
  on('cancel').listen((data) async {
    final id = data?['id'] as String?;
    if (id != null) {
      canceled.add(id);
      if (!networkChange.isCompleted) networkChange.complete();
      queuedIds.remove(id);
      queue.removeWhere((job) => job['id'] == id);
      try {
        final journal = await journalFuture;
        await journal.remove(id);
        if (!runningIds.contains(id)) await journal.clearCheckpoints(id);
      } catch (_) {}
    }
  });
  on('nativeControl').listen((data) async {
    final id = data?['id'];
    final command = data?['command'];
    if (id is! String || command is! String) return;
    nativeActions++;
    try {
      final journal = await journalFuture;
      final job = await journal.job(id);
      if (job == null) return;
      if (command == 'pause') {
        await journal.save({...job, 'paused': true});
        if (runningIds.contains(id)) paused.add(id);
        queue.removeWhere((job) => job['id'] == id);
        queuedIds.remove(id);
        emit('paused', _notificationData(job));
      } else if (command == 'cancel') {
        canceled.add(id);
        await journal.remove(id);
        queue.removeWhere((job) => job['id'] == id);
        queuedIds.remove(id);
        if (!runningIds.contains(id)) await journal.clearCheckpoints(id);
        await _writeResult(id, status: 'canceled');
        emit('canceled', _notificationData(job));
      } else if (command == 'resume' || command == 'retry') {
        final next = {...job, 'paused': false, 'failed': false};
        await journal.save(next);
        final results = await DownloadService.resultsDir();
        await _deleteIfPresent(File('${results.path}/$id.json'));
        canceled.remove(id);
        await queueJob(next);
      }
      if (!networkChange.isCompleted) networkChange.complete();
    } finally {
      nativeActions--;
      if (running == 0 &&
          queue.isEmpty &&
          queuedIds.isEmpty &&
          nativeActions == 0)
        await stop();
    }
  });
  on('stop').listen((_) => stop());

  await ready?.call();
  await restorePendingJobs();
  if (Platform.isAndroid &&
      running == 0 &&
      queuedIds.isEmpty &&
      nativeActions == 0)
    await stop();
}

Map<String, dynamic> _notificationData(Map<String, dynamic> job) => {
  'id': job['id'],
  'title': job['showTitle'],
  'subtitle': job['notificationSubtitle'] ?? job['label'],
};

/// Persist a completion marker the UI reconciles on next launch (covers
/// downloads that finished while the app was killed).
Future<bool> _writeResult(
  String id, {
  required String status,
  String? filePath,
  String? error,
  bool needsFinalize = false,
  String? customUri,
  String? sharedSubDir,
  List<Map<String, dynamic>> subtitles = const [],
}) async {
  try {
    final docs = await DownloadService._documents();
    final dir = Directory(
      '${docs.path}/${DownloadService.sharedDir}/${DownloadService.resultsDirName}',
    );
    await dir.create(recursive: true);
    final f = File('${dir.path}/$id.json');
    final partial = File('${f.path}.tmp');
    await partial.writeAsString(
      jsonEncode({
        'id': id,
        'status': status,
        'filePath': filePath,
        'error': error,
        'needsFinalize': needsFinalize,
        'customUri': customUri,
        'sharedSubDir': sharedSubDir,
        'subtitles': subtitles,
      }),
      flush: true,
    );
    await partial.rename(f.path);
    return true;
  } catch (_) {
    return false;
  }
}

Future<void> _deleteIfPresent(File file) async {
  try {
    await file.delete();
  } on FileSystemException {
    // A retried cleanup can encounter a file already removed.
  }
}

Future<String> _finalizeAndroid(
  String input,
  Map<String, dynamic> job,
  bool Function() canceled,
) async {
  final stem = input.substring(0, input.lastIndexOf('.'));
  final output = '$stem.mp4';
  final partial = File('$output.part');
  final audio = File('$input$hlsAudioSuffix');
  final separateAudio = await audio.exists();
  var local = input;
  final worker = DownloadService._worker;
  final remuxed = await worker.invokeMethod<bool>('remux', {
    'input': input,
    'output': partial.path,
    if (separateAudio) 'audio': audio.path,
  });
  if (canceled()) {
    await _deleteIfPresent(partial);
    await _deleteIfPresent(File(input));
    await _deleteIfPresent(audio);
    return input;
  }
  if (remuxed == true) {
    await partial.rename(output);
    local = output;
  } else if (separateAudio) {
    throw const FormatException('Could not preserve the separate audio track');
  }
  final customUri = job['customUri'] as String?;
  final subDir = job['sharedSubDir'] as String? ?? DownloadService.sharedDir;
  try {
    switch (videoDestination(
      keepPrivate: job['keepPrivate'] as bool,
      locationUri: customUri,
    )) {
      case VideoDestination.privateStorage:
        return local;
      case VideoDestination.detectedVolume:
        final dir = Directory('$customUri/$subDir');
        await dir.create(recursive: true);
        final target = '${dir.path}/${File(local).uri.pathSegments.last}';
        if (await File(target).exists()) return local;
        final staging = File('$target.part');
        try {
          await File(local).copy(staging.path);
          if (canceled()) return local;
          await staging.rename(target);
          return target;
        } finally {
          await _deleteIfPresent(staging);
        }
      case VideoDestination.safTree:
        final path = await worker.invokeMethod<String>('saf', {
          'input': local,
          'tree': customUri,
          'folder': subDir.split('/').last,
        });
        return path ?? local;
      case VideoDestination.publicDownloads:
        final path = await worker.invokeMethod<String>('publicDownloads', {
          'input': local,
          'directory': subDir,
        });
        return path ?? local;
    }
  } catch (_) {
    // Keep a playable private copy when the selected destination disappears.
    return local;
  } finally {
    if (canceled() && local != input) await _deleteIfPresent(File(local));
  }
}

Future<void> _controlIosTransfer(String method, String? id) async {
  if (id == null) return;
  try {
    await DownloadService._iosHls.invokeMethod<void>(method, {'id': id});
  } on PlatformException {
    // The worker also checks the durable journal before publication.
  } on MissingPluginException {
    // Native transfer is optional on other Apple builds.
  }
}

Future<bool> _attachIosTransfer(String id) async {
  try {
    return await DownloadService._iosHls.invokeMethod<bool>('attach', {
          'id': id,
        }) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

Future<bool> _transferIos({
  required String id,
  required List<String> urls,
  required Map<String, String> headers,
  required String output,
  required int connections,
  required bool fragmented,
  required List<Map<String, dynamic>> subtitleRecords,
}) async {
  final docs = await DownloadService._documents();
  if (!output.startsWith('${docs.path}/')) return false;
  final identity = sha256.convert(
    utf8.encode(jsonEncode([urls, headers, fragmented])),
  );
  try {
    return await DownloadService._iosHls.invokeMethod<bool>('transfer', {
          'id': id,
          'identity': identity.toString(),
          'urls': urls,
          'headers': {
            'User-Agent': 'Mozilla/5.0 (Zangetsu) Chrome/120.0',
            ...headers,
          },
          'output': output.substring(docs.path.length + 1),
          'connections': connections,
          'fragmented': fragmented,
          'subtitleRecords': jsonEncode(subtitleRecords),
        }) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
