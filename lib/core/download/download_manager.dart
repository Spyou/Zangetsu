import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:watch_app/core/hive/safe_box.dart';
import 'package:background_downloader/background_downloader.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';

import '../logging/app_logger.dart';
import '../models/episode.dart';
import '../models/video_source.dart';
import '../platform/apple_tv.dart';
import '../repository/catalogue_repository.dart';
import '../torrent/torrent_download_service.dart';
import '../torrent/torrent_prefs.dart';
import '../zmode/metadata_repository.dart';
import '../zmode/zmode_ids.dart';
import 'download_info_writer.dart';
import 'download_prefs.dart';
import 'hls_downloader.dart';
import 'local_files_ios.dart';
import 'download_subtitles.dart';
import 'hls_download_journal.dart';
import 'download_record.dart';
import 'download_service.dart';
import 'external_subtitle_export.dart';
import 'video_destination.dart';

/// Owns offline downloads. Direct-file (MP4/MKV) sources go through
/// background_downloader (true background); HLS (m3u8) sources go through the
/// in-app [HlsDownloader] (segment fetch + decrypt + concat, foreground). Both
/// finish in the public Downloads folder. Records persist in the Hive
/// `downloads` box so the library survives restarts. A [ChangeNotifier] so the
/// UI can rebuild live. See docs/downloads-feature.md.
class DownloadManager extends ChangeNotifier {
  DownloadManager(
    this._repo, [
    DownloadPrefs? downloadPrefs,
    TorrentDownloadService? torrentSvc,
  ]) : _downloadPrefs = downloadPrefs ?? DownloadPrefs(),
       _torrentSvc = torrentSvc ?? TorrentDownloadService();

  /// The ROUTER, not the source repository.
  ///
  /// It dispatches on the url, so a `zm://` episode reaches the metadata
  /// catalogue, which resolves the matched source itself. Asking
  /// [SourceRepository] directly threw `Provider not loaded: zm` for every
  /// metadata title — caught below and shown as "Resolve failed", so no Z Mode
  /// title could be downloaded at all. Same mistake [SubscriptionChecker] had.
  final CatalogueRepository _repo;
  final DownloadPrefs _downloadPrefs;
  final TorrentDownloadService _torrentSvc;

  /// Latest torrent-download progress per id (peers/speed for the UI), kept
  /// out of [DownloadRecord] so it isn't persisted every tick.
  final Map<String, TorrentDownloadProgress> torrentProgress = {};

  /// Bytes fetched and bytes per second for running downloads, for the UI only.
  /// Kept out of [DownloadRecord] so it isn't persisted every tick.
  final Map<String, ({int bytes, double speed})> liveStats = {};

  static const String boxName = 'downloads';
  static const String _sharedDir = 'Zangetsu';

  /// When a source clearly supplies both cuts, keep only the selected one.
  /// Single-cut and unlabelled lists stay untouched; language tracks on a
  /// VideoSource are not separate Sub/Dub links and are never filtered here.
  static List<VideoSource> sourcesForDownloadCategory(
    List<VideoSource> sources,
    String category,
  ) {
    final wanted = switch (category) {
      'sub' => AudioKind.sub,
      'dub' => AudioKind.dub,
      _ => AudioKind.unknown,
    };
    if (wanted == AudioKind.unknown) return sources;

    final hasSub = sources.any((source) => source.kind == AudioKind.sub);
    final hasDub = sources.any((source) => source.kind == AudioKind.dub);
    if (!hasSub || !hasDub) return sources;

    return sources.where((source) => source.kind == wanted).toList();
  }

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map> get _box => Hive.box<Map>(boxName);
  FileDownloader? _dl;
  FileDownloader get _fileDownloader => _dl ??= FileDownloader();
  // Throttles direct-file (MP4) downloads to the "Parallel downloads" setting.
  // background_downloader runs enqueued tasks concurrently, so without this the
  // limit was silently HLS-only. The queue holds extras until a slot frees.
  final MemoryTaskQueue _mp4Queue = MemoryTaskQueue();
  // Small HTTP client for fetching subtitle sidecar files (they're tiny, so a
  // direct GET in the UI isolate beats threading them through the downloaders).
  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(seconds: 30),
    ),
  );

  /// In-memory cache of records, keyed by id (mirrors the Hive box).
  final Map<String, DownloadRecord> _records = {};
  final Set<String> _publishingExternalSubtitles = {};
  // Live DownloadTask objects for in-session control (pause/resume/move).
  final Map<String, DownloadTask> _tasks = {};
  // Remaining fallback mirrors per record (CloudStream-style try-next): when a
  // download fails or saves a web page, we advance to the next candidate.
  final Map<String, List<VideoSource>> _candidates = {};
  StreamSubscription<TaskUpdate>? _sub;
  Future<void>? _directRecovery;
  Future<void>? _hlsRecovery;
  final _directFinalizing = <String>{};

  /// HLS downloads being moved to the picked folder. Their result arrives both
  /// live and as a file, and a second move would find nothing left to move.
  final _finishingIos = <String>{};
  final _directNotificationAt = <String, int>{};

  Future<void> _restoreDirectDownloads() =>
      _directRecovery ??= _recoverDirect();

  Future<void> _recoverDirect() async {
    try {
      final downloader = _fileDownloader;
      await downloader.trackTasks(markDownloadedComplete: false);
      final nativeTasks = (await downloader.allTasks(
        allGroups: true,
      )).whereType<DownloadTask>();
      for (final task in nativeTasks) {
        final record = _records[task.taskId];
        if (record == null || _isCanceled(task.taskId)) {
          await downloader.cancelTaskWithId(task.taskId);
          continue;
        }
        _tasks[task.taskId] = task;
        _mp4Queue.enqueued.add(task);
      }
      await downloader.resumeFromBackground();
      final journal = await DownloadService.directJournal();
      for (final job in await journal.pending()) {
        final id = job['id'] as String;
        final record = _records[id];
        if (record == null ||
            record.status == DownloadStatus.canceled ||
            record.status == DownloadStatus.done ||
            record.status == DownloadStatus.failed) {
          await journal.remove(id);
          continue;
        }
        if (_tasks.containsKey(id) || _directFinalizing.contains(id)) continue;
        final raw = job['task'];
        if (raw is! Map) continue;
        final task = Task.createFromJson(Map<String, dynamic>.from(raw));
        if (task is! DownloadTask || task.taskId != id) continue;
        _tasks[id] = task;
        final tracked = await downloader.database.recordForId(id);
        if (tracked?.task.creationTime == task.creationTime &&
            tracked?.status == TaskStatus.complete) {
          unawaited(
            _onUpdate(TaskStatusUpdate(tracked!.task, TaskStatus.complete)),
          );
        } else if (record.status != DownloadStatus.paused) {
          _mp4Queue.add(task);
        }
      }
    } catch (error) {
      AppLogger.instance.log(
        '[download.recovery] direct recovery failed (${error.runtimeType})',
        level: 'W',
      );
    }
  }

  Future<void> _restoreUnresolvedDownloads(
    List<DownloadRecord> candidates,
  ) async {
    await Future.wait([
      reconcileBackgroundResults(),
      _restoreDirectDownloads(),
    ]);
    if (candidates.isEmpty) return;
    try {
      final journal = await DownloadService.jobJournal();
      for (final record in candidates) {
        if (!identical(_records[record.id], record) ||
            _tasks.containsKey(record.id) ||
            await journal.job(record.id) != null ||
            !identical(_records[record.id], record))
          continue;
        await _resolveAndEnqueue(record);
      }
    } catch (error) {
      AppLogger.instance.log(
        '[download.recovery] source recovery failed (${error.runtimeType})',
        level: 'W',
      );
    }
  }

  Future<void> _forgetDirectJob(String id) async {
    try {
      await (await DownloadService.directJournal()).remove(id);
    } catch (_) {
      // App-private storage may be temporarily unavailable.
    }
  }

  /// Wire notifications + the update streams. Call once at app start.
  void setup() {
    for (final raw in _box.values) {
      final r = DownloadRecord.fromMap(raw);
      _records[r.id] = r;
    }
    // background_downloader persists to Application Support, which tvOS cannot
    // create — constructing FileDownloader there logs errors and can stall boot.
    if (isAppleTv) {
      _listenTorrentDownloads();
      return;
    }
    final dl = _fileDownloader;
    dl.configureNotification(
      running: const TaskNotification('Downloading', '{filename}'),
      complete: const TaskNotification('Downloaded', '{filename}'),
      error: const TaskNotification('Download failed', '{filename}'),
      progressBar: true,
      groupNotificationId: Platform.isAndroid
          ? 'zangetsu-direct-downloads'
          : '',
    );
    _sub = dl.updates.listen(_onUpdate);
    // Route MP4 downloads through the concurrency-limited queue.
    _mp4Queue.maxConcurrent = _downloadPrefs.parallelDownloads;
    dl.addTaskQueue(_mp4Queue);
    // A task the queue couldn't enqueue at all (rare) → same fallback as a
    // failed start: try the next mirror, else mark failed.
    _mp4Queue.enqueueErrors.listen((task) async {
      final rec = _records[task.taskId];
      if (rec == null || rec.status == DownloadStatus.canceled) return;
      AppLogger.instance.log(
        "[download] MP4 couldn't enqueue — ${rec.showTitle} · "
        '${rec.episodeTitle} [${rec.quality}]',
        level: 'E',
      );
      await _forgetDirectJob(rec.id);
      _mp4Queue.taskFinished(task);
      if (await _tryNext(rec)) return;
      _put(
        rec.copyWith(
          status: DownloadStatus.failed,
          error: () => "Couldn't start download",
        ),
      );
      notifyListeners();
    });
    _listenBackgroundService();
    _listenTorrentDownloads();
    unawaited(_publishPreviouslyDownloadedSubtitles());
    unawaited(
      _restoreUnresolvedDownloads([
        for (final record in _records.values)
          if (!record.isTorrent &&
              (record.status == DownloadStatus.queued ||
                  record.status == DownloadStatus.resolving))
            record,
      ]),
    );
  }

  /// Existing completed downloads predate public subtitle copies. Publish them
  /// once in the background too, so users can open those videos directly from
  /// a file browser without having to download the episode again. The publisher
  /// checks each video's actual path, so private videos remain private even if
  /// the setting changes later.
  Future<void> _publishPreviouslyDownloadedSubtitles() async {
    if (!Platform.isAndroid) return;
    for (final rec in _records.values.toList()) {
      if (rec.status == DownloadStatus.done &&
          rec.filePath != null &&
          rec.subtitles.any((s) => s.publicPath == null)) {
        await _publishExternalSubtitles(rec);
      }
    }
  }

  /// Apply a new "Parallel downloads" limit live to BOTH paths — the MP4 queue
  /// here and the HLS service — so a change takes effect on the current batch.
  /// Raising it starts queued episodes right away; lowering it only stops new
  /// ones spawning (running downloads are never interrupted).
  void setParallel(int n) {
    final v = n.clamp(DownloadPrefs.parallelMin, DownloadPrefs.parallelMax);
    _mp4Queue.maxConcurrent = v;
    // The queue only re-checks on add/finish, not when maxConcurrent changes —
    // so nudge it, otherwise raising the limit wouldn't start queued downloads
    // until the current one ended.
    _mp4Queue.advanceQueue();
    if (!isAppleTv) {
      try {
        DownloadService.instance.invoke('setParallel', {'n': v});
      } catch (_) {}
    }
  }

  /// Apply progress/done/failed events the foreground-service isolate sends for
  /// HLS downloads (live, while the UI is alive).
  void _listenBackgroundService() {
    // tvOS (and any host without the plugin) — touching FlutterBackgroundService
    // throws as soon as the platform instance is read.
    if (isAppleTv) return;
    try {
      final svc = DownloadService.instance;
      svc.on('progress').listen((d) {
        final id = d?['id'] as String?;
        if (id == null) return;
        final rec = _records[id];
        if (rec == null ||
            rec.status == DownloadStatus.canceled ||
            rec.status == DownloadStatus.paused ||
            rec.status == DownloadStatus.done)
          return;
        final p = (d?['progress'] as num?)?.toDouble() ?? rec.progress;
        liveStats[id] = (
          bytes: (d?['bytes'] as num?)?.toInt() ?? 0,
          speed: (d?['speed'] as num?)?.toDouble() ?? 0,
        );
        _put(rec.copyWith(status: DownloadStatus.downloading, progress: p));
        notifyListeners();
      });
      for (final status in [
        DownloadStatus.queued,
        DownloadStatus.paused,
        DownloadStatus.canceled,
        DownloadStatus.downloading,
        DownloadStatus.finalizing,
        DownloadStatus.waitingForNetwork,
        DownloadStatus.retrying,
      ]) {
        svc.on(status.name).listen((d) {
          final rec = _records[d?['id']];
          if (rec == null ||
              _isCanceled(rec.id) ||
              rec.status == DownloadStatus.done ||
              (rec.status == DownloadStatus.paused &&
                  status != DownloadStatus.queued &&
                  status != DownloadStatus.canceled))
            return;
          _put(rec.copyWith(status: status));
          notifyListeners();
        });
      }
      svc.on('done').listen((d) async {
        final id = d?['id'] as String?;
        if (id == null) return;
        final rec = _records[id];
        if (rec == null ||
            rec.status == DownloadStatus.canceled ||
            rec.status == DownloadStatus.done)
          return;
        if (Platform.isIOS && !_finishingIos.add(id)) return;
        _applyHlsSubtitles(rec, d?['subtitles']);
        _candidates.remove(id);
        var path = d?['filePath'] as String?;
        // The isolate handed back the local .ts temp; remux it to a real .mp4
        // (Android) and move it into shared storage / the user's SAF folder here.
        if (path != null &&
            (d?['needsFinalize'] == true || _leavesAppStorageIos)) {
          // Say so. Joining, remuxing and moving rewrite the whole file, and
          // the progress bar only ever measured the fetch — so it has been
          // sitting at 100% through all of it, looking hung.
          _put(
            (_records[id] ?? rec).copyWith(status: DownloadStatus.finalizing),
          );
          notifyListeners();
          final finalized = await _finalizeHls(
            path,
            customUri: d?['customUri'] as String? ?? _folderIos,
            subDir: d?['sharedSubDir'] as String? ?? _showDirIos(rec),
          );
          if (finalized != null) path = finalized;
        }
        await _markDone(rec, path);
        _finishingIos.remove(id);
        notifyListeners();
      });
      svc.on('failed').listen((d) async {
        final id = d?['id'] as String?;
        if (id == null) return;
        final rec = _records[id];
        if (rec == null || d?['canceled'] == true) return;
        final err = d?['error'] as String? ?? 'Download failed';
        AppLogger.instance.log(
          '[download] HLS failed — ${rec.showTitle} · ${rec.episodeTitle} '
          '[${rec.quality}]: $err',
          level: 'E',
        );
        if (await _tryNext(rec)) return; // fell back to another mirror
        _put(rec.copyWith(status: DownloadStatus.failed, error: () => err));
        notifyListeners();
      });
    } catch (_) {
      // Plugin absent — HLS background path unavailable on this platform.
    }
  }

  void _applyHlsSubtitles(DownloadRecord record, Object? encoded) {
    if (encoded is! List || encoded.isEmpty || record.subtitles.isNotEmpty)
      return;
    final subtitles = encoded
        .whereType<Map>()
        .map(OfflineSubtitle.fromMap)
        .where((subtitle) => subtitle.path.isNotEmpty)
        .toList();
    if (subtitles.isNotEmpty) _put(record.copyWith(subtitles: subtitles));
  }

  /// Apply progress events from the native torrent download engine onto records
  /// (peers/speed are cached in [torrentProgress] for the UI).
  void _listenTorrentDownloads() {
    // Android-only Method/EventChannel — tvOS has no torrent engine.
    if (isAppleTv) return;
    _torrentSvc.events().listen((p) async {
      final rec = _records[p.id];
      if (rec == null || rec.status == DownloadStatus.canceled) return;
      torrentProgress[p.id] = p;
      switch (p.status) {
        case 'done':
          _candidates.remove(p.id);
          await _markDone(rec, p.filePath);
        case 'failed':
          _put(
            rec.copyWith(
              status: DownloadStatus.failed,
              error: () => p.error ?? 'Torrent download failed',
            ),
          );
        case 'paused':
          _put(rec.copyWith(status: DownloadStatus.paused));
        case 'canceled':
          _put(rec.copyWith(status: DownloadStatus.canceled, progress: 0));
        default: // queued | downloading | copying — keep it "downloading"
          _put(
            rec.copyWith(
              status: DownloadStatus.downloading,
              progress: p.progress,
            ),
          );
      }
      notifyListeners();
    });
  }

  /// Apply completion markers the background service wrote while the UI was
  /// away (app backgrounded or killed), finalizing + marking done. Safe to
  /// call on every resume: handled markers are deleted, and records already
  /// done/canceled are skipped. Non-blocking; call with unawaited.
  Future<void> reconcileBackgroundResults() =>
      _hlsRecovery ??= _recoverBackgroundHlsJobs().whenComplete(() {
        _hlsRecovery = null;
      });

  /// Read completion markers written by the service while the app was killed,
  /// apply them to records, then delete them.
  Future<void> _reconcileServiceResults() async {
    try {
      final dir = await DownloadService.resultsDir();
      if (!await dir.exists()) return;
      await for (final entity in dir.list()) {
        if (entity is! File || !entity.path.endsWith('.json')) continue;
        try {
          final m = jsonDecode(await entity.readAsString()) as Map;
          final id = m['id'] as String?;
          final rec = id == null ? null : _records[id];
          if (rec != null &&
              rec.status != DownloadStatus.done &&
              rec.status != DownloadStatus.canceled) {
            final status = m['status'] as String?;
            if (status == 'done') {
              // Already being moved: its file stays for the next look.
              if (Platform.isIOS && !_finishingIos.add(id!)) continue;
              _applyHlsSubtitles(rec, m['subtitles']);
              _candidates.remove(id);
              var path = m['filePath'] as String?;
              // App was killed before the live finalize ran — remux + move now.
              if (path != null &&
                  (m['needsFinalize'] == true || _leavesAppStorageIos)) {
                _put(
                  (_records[id] ?? rec).copyWith(
                    status: DownloadStatus.finalizing,
                  ),
                );
                notifyListeners();
                final finalized = await _finalizeHls(
                  path,
                  customUri: m['customUri'] as String? ?? _folderIos,
                  subDir: m['sharedSubDir'] as String? ?? _showDirIos(rec),
                );
                if (finalized != null) path = finalized;
              }
              await _markDone(rec, path);
              _finishingIos.remove(id);
            } else if (status == 'canceled') {
              _put(rec.copyWith(status: DownloadStatus.canceled, progress: 0));
            } else if (status == 'failed') {
              final err = m['error'] as String? ?? 'Download failed';
              AppLogger.instance.log(
                '[download] HLS failed (finished offline) — '
                '${rec.showTitle} · ${rec.episodeTitle}: $err',
                level: 'E',
              );
              _put(
                rec.copyWith(status: DownloadStatus.failed, error: () => err),
              );
            }
          }
        } catch (_) {}
        try {
          await entity.delete();
        } catch (_) {}
      }
      notifyListeners();
    } catch (_) {}
  }

  /// Reconcile completed work first, then ask the foreground service to resume
  /// any HLS jobs whose isolate was stopped with the app process.
  Future<void> _recoverBackgroundHlsJobs() async {
    await _reconcileServiceResults();
    try {
      final journal = await DownloadService.jobJournal();
      var hasPendingJobs = false;
      for (final job in await journal.pending()) {
        final id = job['id'] as String?;
        final rec = id == null ? null : _records[id];
        if (rec == null ||
            rec.isTorrent ||
            rec.status == DownloadStatus.done ||
            rec.status == DownloadStatus.canceled ||
            rec.status == DownloadStatus.unsupported) {
          if (id != null) await journal.remove(id);
          continue;
        }
        if (job['paused'] != true && job['failed'] != true)
          hasPendingJobs = true;
      }
      if (!hasPendingJobs) return;

      final service = DownloadService.instance;
      if (await service.isRunning()) {
        service.invoke('sync');
      } else {
        await service.startService();
      }
    } catch (e) {
      AppLogger.instance.log(
        '[download.recovery] could not resume HLS jobs (${e.runtimeType})',
        level: 'W',
      );
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  // ── Reads ────────────────────────────────────────────────────────────────

  List<DownloadRecord> get all =>
      _records.values.toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  /// Records grouped by show, newest show first.
  Map<String, List<DownloadRecord>> get byShow {
    final out = <String, List<DownloadRecord>>{};
    for (final r in all) {
      (out[r.showId] ??= []).add(r);
    }
    return out;
  }

  DownloadRecord? recordFor(String sourceId, String showId, String episodeId) =>
      _records[_idFor(sourceId, showId, episodeId)];

  /// Finished download for this episode, even when today's title page differs
  /// from the one it was saved from (source page then, metadata page now —
  /// the keys embed the opening page). Exact keys first; then the source
  /// episode URL (identical URL = identical file); then MAL id + episode
  /// number. Title-only matching is deliberately absent: remakes share
  /// titles, and playing the wrong file is worse than streaming.
  Future<DownloadRecord?> finishedForEpisode({
    required String sourceId,
    required String showId,
    required String episodeId,
    String? episodeUrl,
    int? malId,
    double? episodeNumber,
  }) async {
    final exact = recordFor(sourceId, showId, episodeId);
    if (exact != null && await filePresent(exact)) return exact;
    final candidates = <DownloadRecord>[];
    for (final r in _records.values) {
      if (r.status != DownloadStatus.done) continue;
      if (episodeUrl != null &&
          episodeUrl.isNotEmpty &&
          r.episodeUrl == episodeUrl) {
        candidates.insert(0, r);
        continue;
      }
      if (malId != null &&
          r.malId == malId &&
          episodeNumber != null &&
          r.episodeNumber == episodeNumber) {
        candidates.add(r);
      }
    }
    for (final r in candidates) {
      if (await filePresent(r)) return r;
    }
    return null;
  }

  /// True when a finished record's file is still on disk and playable.
  /// Same leniency as [pruneMissing]: a content:// URI that can't be checked
  /// counts as present, so a transient SAF failure never reads as deleted.
  /// Read-only: never prunes, moves, or rewrites anything.
  Future<bool> filePresent(DownloadRecord rec) async {
    if (rec.status != DownloadStatus.done) return false;
    final fp = rec.filePath;
    if (fp == null || fp.isEmpty) return false;
    try {
      if (isUriPath(fp)) return await _documentExists(fp);
      return await File(fp).exists();
    } catch (_) {
      return false;
    }
  }

  // ── Restore ──────────────────────────────────────────────────────────────

  /// Null off phones, where downloads don't outlive the app.
  DownloadInfoWriter? get _infoWriter =>
      GetIt.instance.isRegistered<DownloadInfoWriter>()
      ? GetIt.instance<DownloadInfoWriter>()
      : null;

  /// Whether a download found on disk is missing here. False while the same
  /// episode is downloading, or when its saved file still opens.
  Future<bool> wantsRestored(String id) async {
    final current = _records[id];
    if (current == null) return true;
    return !current.isActive && !await filePresent(current);
  }

  void addRestored(List<DownloadRecord> records) {
    if (records.isEmpty) return;
    records.forEach(_put);
    notifyListeners();
  }

  // ── Enqueue ───────────────────────────────────────────────────────────────

  /// Persist a [DownloadStatus.queued] record for each episode, then resolve +
  /// enqueue them in the background. Safe to not await.
  Future<void> enqueueEpisodes({
    required String sourceId,
    required String showId,
    required String showTitle,
    String? cover,
    Map<String, String>? coverHeaders,
    required String showUrl,
    required String category,
    required String quality,
    required List<Episode> episodes,
    required int nowMs,
    int? malId,
  }) async {
    // Best-effort notification permission so the progress notification shows.
    try {
      await Permission.notification.request();
    } catch (_) {}

    // First-episode-first: dispatch in (season, number) order so E1 resolves +
    // starts before later episodes, regardless of selection order upstream.
    // The HLS queue and MP4 queue are both FIFO, so dispatch order is start
    // order. ponytail: sort here, not in every caller.
    final ordered = [...episodes]
      ..sort((a, b) {
        final s = (a.season ?? 0).compareTo(b.season ?? 0);
        return s != 0 ? s : (a.number ?? 0).compareTo(b.number ?? 0);
      });
    final pending = <DownloadRecord>[];
    for (final ep in ordered) {
      final id = _idFor(sourceId, showId, ep.id);
      final existing = _records[id];
      // Skip ones already done or in flight.
      if (existing != null &&
          (existing.status == DownloadStatus.done || existing.isActive)) {
        continue;
      }
      final rec = DownloadRecord(
        id: id,
        sourceId: sourceId,
        showId: showId,
        showTitle: showTitle,
        cover: cover,
        coverHeaders: coverHeaders,
        showUrl: showUrl,
        episodeId: ep.id,
        episodeUrl: ep.url,
        episodeNumber: ep.number,
        episodeSeason: ep.season,
        episodeTitle: ep.title,
        episodeThumbnail: ep.thumbnail,
        category: category,
        quality: quality,
        malId: malId,
        createdAt: nowMs,
      );
      _put(rec);
      pending.add(rec);
    }
    notifyListeners();

    for (final rec in pending) {
      await _resolveAndEnqueue(rec);
    }
  }

  /// Enqueue a single episode against an ALREADY-CHOSEN source (the CloudStream
  /// "pick a server" flow) — no re-resolution, so the exact url + headers the
  /// player would stream are what we download.
  Future<void> enqueueSource({
    required String sourceId,
    required String showId,
    required String showTitle,
    String? cover,
    Map<String, String>? coverHeaders,
    required String showUrl,
    required String category,
    required Episode episode,
    required VideoSource source,
    required String qualityLabel,
    required int nowMs,
    int? malId,
    List<VideoSource> fallbacks = const [],
  }) async {
    try {
      await Permission.notification.request();
    } catch (_) {}
    // Carry the outgoing file on the new record so it survives a restart —
    // in memory it was lost if the app died mid re-download, stranding the old
    // file for good. A previous supersededPath wins if this record never got a
    // file of its own (a re-download that failed, then was retried).
    final replacing = _records[_idFor(sourceId, showId, episode.id)];
    if (replacing?.isActive == true) return;
    final outgoing = (replacing?.filePath?.isNotEmpty ?? false)
        ? replacing!.filePath
        : replacing?.supersededPath;
    final rec = DownloadRecord(
      id: _idFor(sourceId, showId, episode.id),
      sourceId: sourceId,
      showId: showId,
      showTitle: showTitle,
      cover: cover,
      coverHeaders: coverHeaders,
      showUrl: showUrl,
      episodeId: episode.id,
      episodeUrl: episode.url,
      episodeNumber: episode.number,
      episodeSeason: episode.season,
      episodeTitle: episode.title,
      episodeThumbnail: episode.thumbnail,
      category: category,
      quality: qualityLabel,
      malId: malId,
      supersededPath: outgoing,
      createdAt: nowMs,
    );
    _put(rec);
    notifyListeners();
    // The user's chosen source first, then the other mirrors as fallback (so a
    // dead mirror auto-advances instead of just failing).
    _candidates[rec.id] = [
      source,
      ...fallbacks.where((s) => s.url != source.url),
    ];
    await _enqueueTaskFor(rec, source);
  }

  /// Resolve a source for [rec] (batch path) then enqueue it, keeping the rest
  /// as fallback mirrors.
  Future<void> _resolveAndEnqueue(DownloadRecord rec) async {
    _put(rec.copyWith(status: DownloadStatus.resolving));
    notifyListeners();
    try {
      final sources = await _repo.sources(
        rec.episodeUrl,
        sourceId: rec.sourceId,
      );
      if (_isCanceled(rec.id)) return; // canceled while resolving
      final ranked = _ranked(sources, rec.quality, category: rec.category);
      if (ranked.isEmpty) {
        // Everything this source offers is a manifest. Another source may
        // serve real files — that is worth trying before saying no.
        if (await _tryAnotherSource(rec) || _isCanceled(rec.id)) return;
        AppLogger.instance.log(
          '[download] no downloadable source — ${rec.showTitle} · '
          '${rec.episodeTitle} (${sources.length} source(s), all DASH/unusable)',
          level: 'E',
        );
        _put(
          rec.copyWith(
            status: DownloadStatus.unsupported,
            error: () => 'No downloadable (non-HLS) source',
          ),
        );
        notifyListeners();
        return;
      }
      _candidates[rec.id] = ranked;
      await _enqueueTaskFor(rec, ranked.first);
    } catch (e) {
      if (_isCanceled(rec.id)) return;
      AppLogger.instance.log(
        'download resolve failed (${rec.showTitle}): $e',
        level: 'E',
      );
      _put(
        rec.copyWith(
          status: DownloadStatus.failed,
          error: () => 'Resolve failed',
        ),
      );
      notifyListeners();
    }
  }

  /// Advance [rec] to its next fallback mirror. Returns true if one was
  /// enqueued or the record was canceled, false when mirrors are exhausted.
  Future<bool> _tryNext(DownloadRecord rec) async {
    if (_isCanceled(rec.id)) return true;
    final cands = _candidates[rec.id];
    if (cands != null && cands.length > 1) {
      cands.removeAt(0); // drop the one that just failed
      if (cands.isNotEmpty) {
        _put(rec.copyWith(status: DownloadStatus.resolving, progress: 0));
        notifyListeners();
        await _enqueueTaskFor(rec, cands.first);
        return true;
      }
    }
    // Mirrors exhausted. They all came from ONE source, so a source that is
    // undownloadable is undownloadable on every server it offers — AnimePahe
    // serves DASH from all of them. Ask the catalogue for another source
    // before giving up.
    final found = await _tryAnotherSource(rec);
    return found || _isCanceled(rec.id);
  }

  /// Records currently mid-sweep, so a record can't start a second one for
  /// itself while the first is still running.
  final Set<String> _sweeping = {};

  /// Find a source that can actually produce a file, in ONE sweep.
  ///
  /// Auto Resolve already walks every candidate in priority order; this hands
  /// it the extra condition downloading needs, so it keeps going past a source
  /// whose streams are all manifests instead of settling on it. One sweep, not
  /// one sweep per rejected source — that was quadratic and froze the app.
  Future<bool> _tryAnotherSource(DownloadRecord rec) async {
    if (!ZmodeIds.isZ(rec.episodeUrl))
      return false; // only the catalogue sweeps
    if (!GetIt.I.isRegistered<MetadataRepository>()) return false;
    if (_sweeping.contains(rec.id))
      return false; // already looking for this one
    _sweeping.add(rec.id);
    try {
      final next = await GetIt.I<MetadataRepository>().sourcesWhere(
        rec.episodeUrl,
        (streams) => sourcesForDownloadCategory(
          streams,
          rec.category,
        ).any((s) => !isDash(s)),
      );
      if (_isCanceled(rec.id)) return true;
      final ranked = _ranked(next.streams, rec.quality, category: rec.category);
      if (ranked.isEmpty) return false;
      AppLogger.instance.log(
        '[download] ${rec.showTitle} · ${rec.episodeTitle}: swept past the '
        'undownloadable sources to ${next.sourceId}',
      );
      _candidates[rec.id] = ranked;
      _put(rec.copyWith(status: DownloadStatus.resolving, progress: 0));
      notifyListeners();
      await _enqueueTaskFor(rec, ranked.first);
      return true;
    } catch (e) {
      if (_isCanceled(rec.id)) return true;
      AppLogger.instance.log(
        'download: no downloadable source for ${rec.showTitle}: $e',
        level: 'E',
      );
      return false;
    } finally {
      _sweeping.remove(rec.id);
    }
  }

  /// Start [rec] from a concrete [source] — HLS via the in-app segment
  /// downloader, everything else via background_downloader.
  Future<void> _enqueueTaskFor(DownloadRecord rec, VideoSource source) async {
    if (_isCanceled(rec.id)) return; // don't (re)start a canceled download
    // Save any soft subtitles this source advertises, in parallel with the
    // video (they're tiny and best-effort — never block or fail the download).
    if (_isHls(source)) {
      await _startHlsDownload(rec, source);
      return;
    }
    unawaited(_fetchSubtitles(rec, source));
    if (isTorrentSource(source)) {
      await _startTorrentDownload(rec, source);
      return;
    }
    final filename =
        '${_safe(rec.showTitle)}_E${rec.episodeNumber?.toInt() ?? ''}'
        '_${_safe(rec.quality)}${_ext(source.url)}';
    final displayName =
        '${rec.showTitle} · E${rec.episodeNumber?.toInt() ?? ''}';
    final headers = source.headers ?? const <String, String>{};
    // Flaky file hosts (4khdhub's HubCloud/gamerxyt CDN) drop the connection
    // mid-transfer. retries + allowPause let background_downloader RESUME from
    // the partial (the host supports range — mpv can seek it) on each drop
    // instead of restarting from 0. waitingToRetry / negative retry-progress
    // are already handled in _onUpdate, so this only adds resilience.
    // A picked SAF folder (content://) streams straight into that tree. A
    // detected drive (a plain volume path) or the default both download to
    // app-docs first — _finish then moves a drive download onto the volume.
    // A picked SAF folder (content://) streams straight into that tree, which
    // would put the file in public storage. keepPrivate overrides that: stream
    // to app-docs like the default, and never move it out.
    final safUri =
        videoDestination(
              keepPrivate: _downloadPrefs.keepPrivate,
              locationUri: _downloadPrefs.locationUri,
            ) ==
            VideoDestination.safTree
        ? _downloadPrefs.locationUri
        : null;
    final showTree = safUri == null
        ? null
        : await _showFolderIn(safUri, rec.showTitle);
    final DownloadTask task = showTree != null
        // Custom SAF folder: stream straight into the user's picked directory
        // (the file ends up as a content:// URI — see _finish). No post-move.
        ? UriDownloadTask(
            taskId: rec.id,
            url: source.url,
            filename: filename,
            headers: headers,
            directoryUri: Uri.parse(showTree),
            updates: Updates.statusAndProgress,
            retries: 5,
            allowPause: true,
            displayName: displayName,
          )
        : DownloadTask(
            taskId: rec.id,
            url: source.url,
            filename: filename,
            headers: headers,
            directory:
                '$_sharedDir/${_safe(rec.showTitle)}/.direct/${rec.id}/${rec.createdAt}',
            baseDirectory: BaseDirectory.applicationDocuments,
            updates: Updates.statusAndProgress,
            retries: 5,
            allowPause: true,
            displayName: displayName,
          );
    await _restoreDirectDownloads();
    if (_isCanceled(rec.id)) return;
    final journal = await DownloadService.directJournal();
    await journal.save({'id': rec.id, 'task': task.toJson()});
    if (_isCanceled(rec.id)) {
      await journal.remove(rec.id);
      return;
    }
    _tasks[rec.id] = task;
    // Mark it waiting ("Queued"); the queue enqueues it when a parallel slot is
    // free (→ enqueued/running in _onUpdate). Start failures come back via
    // _mp4Queue.enqueueErrors + _onUpdate's failed case.
    // From the current record: subtitles may have been saved since [rec].
    _put(
      (_records[rec.id] ?? rec).copyWith(
        status: DownloadStatus.queued,
        progress: 0,
      ),
    );
    notifyListeners();
    _mp4Queue.add(task);
  }

  /// Hand an HLS source to the foreground-service isolate so it downloads in
  /// true background. We resolve the path here (UI isolate owns path_provider),
  /// start the service, and dispatch the job; progress/done/failed come back via
  /// [_listenBackgroundService].
  Future<void> _startHlsDownload(DownloadRecord rec, VideoSource source) async {
    _put(rec.copyWith(status: DownloadStatus.downloading, progress: 0));
    notifyListeners();
    HlsDownloadJournal? journal;
    try {
      final docs = await getApplicationDocumentsDirectory();
      final safeShow = _safe(rec.showTitle);
      final dir = Directory(
        '${docs.path}/$_sharedDir/$safeShow/.hls/${rec.id}/${rec.createdAt}',
      );
      await dir.create(recursive: true);
      // Download the concatenated TS to a local temp with an honest .ts name;
      // the main isolate finalizes it (remux → real .mp4 on Android, else keep
      // the .ts) once the service reports done — see _finalizeHls.
      final outputPath =
          '${dir.path}/${safeShow}_E${rec.episodeNumber?.toInt() ?? ''}'
          '_${_safe(rec.quality)}.ts';

      // Background HLS isolate needs flutter_background_service (Android/iOS only).
      if (isAppleTv) {
        throw UnsupportedError(
          'Background HLS downloads are not available on Apple TV',
        );
      }

      final job = <String, dynamic>{
        'id': rec.id,
        'url': source.url,
        'headers': source.headers ?? const <String, String>{},
        'outputPath': outputPath,
        'quality': rec.quality,
        'label': 'E${rec.episodeNumber?.toInt() ?? ''}',
        'showTitle': rec.showTitle,
        'sharedSubDir': '$_sharedDir/$safeShow',
        // Preserve the destination selected when this job was queued.
        'customUri': _downloadPrefs.locationUri,
        'keepPrivate': _downloadPrefs.keepPrivate,
        'notificationSubtitle': _notificationSubtitle(rec),
        'subtitles': [for (final sub in source.subtitles) sub.toJson()],
        'subtitleStem': '${safeShow}_E${rec.episodeNumber?.toInt() ?? ''}',
        // How many episodes run at once + segment connections per download.
        'parallel': _downloadPrefs.parallelDownloads,
        'connections': _downloadPrefs.connectionsPerDownload,
      };
      journal = await DownloadService.jobJournal();
      final results = await DownloadService.resultsDir();
      final oldResult = File('${results.path}/${rec.id}.json');
      if (await oldResult.exists()) await oldResult.delete();
      await journal.save(job);
      if (_isCanceled(rec.id)) {
        await journal.remove(rec.id);
        return;
      }

      final service = DownloadService.instance;
      if (await service.isRunning()) {
        service.invoke('download', job);
      } else if (!await service.startService()) {
        if (_isCanceled(rec.id)) return;
        _put(rec.copyWith(status: DownloadStatus.queued));
        notifyListeners();
      }
    } catch (_) {
      await journal?.remove(rec.id);
      if (_isCanceled(rec.id)) return;
      if (await _tryNext(rec)) return;
      _put(
        rec.copyWith(
          status: DownloadStatus.failed,
          error: () => "Couldn't start download",
        ),
      );
      notifyListeners();
    }
  }

  /// Native TS→MP4 remux channel (Android only). See MainActivity + TsRemuxer.
  static const MethodChannel _downloadChannel = MethodChannel(
    'zangetsu/download',
  );

  /// Remux the concatenated-TS file at [input] into a real MP4 at [output] via
  /// the native MediaMuxer (stream-copy). Returns true on success; false on
  /// non-Android and on any native failure, so callers fall back to a `.ts`.
  Future<bool> _remuxToMp4(String input, String output) async {
    if (!Platform.isAndroid) return false;
    // A stream that kept its audio in a separate rendition left it beside the
    // video (see HlsDownloader); mux it back in so the episode has sound.
    final audio = [for (final f in await hlsAudioFiles(input)) f.path];
    try {
      var ok = await _remux(input, output, audio);
      if (!ok && audio.isNotEmpty) {
        // The audio file may be in a form the muxer can't read: a picture
        // without sound still beats losing the remux.
        debugPrint('[dl] remux with separate audio failed, retrying without');
        ok = await _remux(input, output, const []);
      }
      return ok;
    } catch (_) {
      return false;
    } finally {
      await deleteHlsAudioFiles(input);
    }
  }

  Future<bool> _remux(String input, String output, List<String> audio) async {
    final ok = await _downloadChannel
        .invokeMethod<bool>('remuxTsToMp4', {
          'input': input,
          'output': output,
          if (audio.isNotEmpty) 'audio': audio,
        })
        // MediaMuxer can sit forever on a stream it cannot parse, and a
        // native call that never returns is not an error — nothing throws,
        // the await simply never completes and the download is stuck at
        // 100% until the app is force-stopped. Falling back to the .ts
        // costs seeking; hanging costs the download.
        .timeout(_remuxTimeout, onTimeout: () => false);
    return ok ?? false;
  }

  /// Long enough for a slow phone to stream-copy a 1080p episode, short
  /// enough that a wedged muxer doesn't hold the download all day.
  static const Duration _remuxTimeout = Duration(minutes: 5);

  /// Storage volumes downloads can target WITHOUT the SAF picker (internal +
  /// any USB/SSD/SD drive), for the TV location picker. Each is a plain
  /// app-specific external path stored as the download location. Android only;
  /// empty elsewhere.
  Future<List<({String path, String label, bool removable})>>
  listDownloadVolumes() async {
    if (!Platform.isAndroid) return const [];
    try {
      final raw = await _downloadChannel.invokeMethod<List<dynamic>>(
        'listDownloadVolumes',
      );
      if (raw == null) return const [];
      return raw.map((e) {
        final m = (e as Map).cast<String, dynamic>();
        return (
          path: m['path'] as String,
          label: (m['label'] as String?) ?? 'Storage',
          removable: (m['removable'] as bool?) ?? false,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  // iOS finishes HLS downloads by itself, even while the app is closed. It only
  // knows the app's own storage, so they still have to move to a picked folder.
  String? get _folderIos => Platform.isIOS ? _downloadPrefs.locationUri : null;

  bool get _leavesAppStorageIos =>
      _folderIos != null && !_downloadPrefs.keepPrivate;

  String? _showDirIos(DownloadRecord rec) =>
      Platform.isIOS ? '$_sharedDir/${_safe(rec.showTitle)}' : null;

  /// Finalizes an HLS download the isolate left as a local `.ts` temp: on Android
  /// remux it into a real, seekable `.mp4` (falling back to the `.ts` if the
  /// remux can't handle the stream); iOS keeps the `.ts` (no MediaMuxer, and mpv
  /// plays a correctly-named `.ts` fine — the frame-skipping was purely the old
  /// `.mp4` mislabel). Then move the result into the custom SAF folder or public
  /// Downloads. Returns the final stored path (or the local one on move failure).
  Future<String?> _finalizeHls(
    String tsPath, {
    String? customUri,
    String? subDir,
  }) async {
    final dir = subDir ?? _sharedDir;
    // A detected drive is a plain volume path (not a content:// SAF tree) — an
    // app-specific external dir we can write to with plain File I/O. Remux the
    // .ts into a real .mp4 STRAIGHT onto the volume, avoiding a big post-move.
    final dest = videoDestination(
      // keepPrivate is read live from the singleton; `customUri` stays the
      // enqueue-time snapshot it has always been, so a mid-flight folder
      // change behaves exactly as before.
      keepPrivate: _downloadPrefs.keepPrivate,
      locationUri: customUri,
    );
    final isVolume = dest == VideoDestination.detectedVolume;
    if (isVolume && Platform.isAndroid) {
      try {
        final destDir = Directory('$customUri/$dir');
        await destDir.create(recursive: true);
        final mp4 =
            '${destDir.path}/${_withExt(tsPath.split('/').last, 'mp4')}';
        if (await _remuxToMp4(tsPath, mp4)) {
          try {
            await File(tsPath).delete();
          } catch (_) {}
          return mp4;
        }
        // Remux couldn't handle the stream → keep the .ts, on the volume.
        return await _moveToVolume(tsPath, customUri!, dir) ?? tsPath;
      } catch (_) {
        return tsPath; // volume write failed → keep the local temp
      }
    }
    if (isVolume) {
      // iOS (no MediaMuxer): just move the .ts onto the chosen location.
      return await _moveToVolume(tsPath, customUri!, dir) ?? tsPath;
    }

    // ── Picked SAF folder / default public Downloads (unchanged) ──
    var publish = tsPath; // already an honest .ts
    if (Platform.isAndroid) {
      final mp4 = _withExt(tsPath, 'mp4');
      final remuxed = mp4 != tsPath && await _remuxToMp4(tsPath, mp4);
      debugPrint(
        '[dl] HLS finalize: ${remuxed ? 'remuxed to mp4' : 'kept .ts'}',
      );
      if (remuxed) {
        publish = mp4;
        try {
          await File(tsPath).delete();
        } catch (_) {}
      }
      // Remux failed on an odd stream → keep the honestly-labelled .ts.
    }
    if (dest == VideoDestination.safTree) {
      final moved = await _moveIntoTree(
        publish,
        await _showFolderIn(customUri!, dir.split('/').last),
        publish.split('/').last,
      );
      return moved ?? publish;
    }
    if (dest != VideoDestination.publicDownloads) {
      // privateStorage: the remuxed file is already in app-documents.
      return publish;
    }
    try {
      final moved = await _fileDownloader.moveFileToSharedStorage(
        publish,
        SharedStorage.downloads,
        directory: dir,
      );
      return moved ?? publish;
    } catch (_) {
      return publish;
    }
  }

  /// Move a finished local file onto a detected drive (a plain app-specific
  /// external volume path — USB/SSD/SD). Cross-filesystem, so copy+delete
  /// (rename fails across mounts). Returns the new path, or null on failure so
  /// the caller keeps the local copy.
  Future<String?> _moveToVolume(
    String localPath,
    String volumeBase,
    String subDir,
  ) async {
    try {
      final dir = Directory(pathInFolder(volumeBase, subDir));
      await dir.create(recursive: true);
      final dest = '${dir.path}/${localPath.split('/').last}';
      await File(localPath).copy(dest);
      try {
        await File(localPath).delete();
      } catch (_) {}
      return dest;
    } catch (_) {
      return null;
    }
  }

  /// [path] with its extension swapped to [ext] (e.g. `foo.ts` → `foo.mp4`).
  String _withExt(String path, String ext) {
    final slash = path.lastIndexOf('/');
    final dot = path.lastIndexOf('.');
    final base = dot > slash ? path.substring(0, dot) : path;
    return '$base.$ext';
  }

  /// Save this download's subtitles beside it, from both places they come in:
  /// the sidecar files a [source] advertises, and — for HLS — the subtitle
  /// renditions named in the master playlist.
  ///
  /// The second is why a downloaded episode could come back with none. An HLS
  /// stream carries its subtitles as their own rendition, nothing read the
  /// master's `#EXT-X-MEDIA:TYPE=SUBTITLES` lines, and the remux to MP4 cannot
  /// carry a subtitle track anyway — MediaMuxer refuses the format and
  /// [TsRemuxer] logs it as unsupported. Pulled out as a sidecar they survive.
  ///
  /// Best-effort: stored in private app storage, idempotent (skips if already
  /// saved), and any failure just leaves the download without sidecar subs.
  Future<void> _fetchSubtitles(DownloadRecord rec, VideoSource source) async {
    final fromHls = _isHls(source);
    if (source.subtitles.isEmpty && !fromHls) return;
    final live = _records[rec.id];
    if (live == null || live.status == DownloadStatus.canceled) return;
    if (live.subtitles.isNotEmpty)
      return; // already saved (e.g. a retry mirror)
    try {
      final docs = await getApplicationDocumentsDirectory();
      final safeShow = _safe(rec.showTitle);
      final dir = Directory('${docs.path}/$_sharedDir/$safeShow/subs');
      await dir.create(recursive: true);
      final epTag = 'E${rec.episodeNumber?.toInt() ?? ''}';
      final saved = await downloadSubtitles(
        dio: _dio,
        directory: dir,
        fileStem: '${safeShow}_$epTag',
        url: source.url,
        headers: source.headers ?? const {},
        subtitles: source.subtitles,
        fromHls: fromHls,
        canceled: () => _isCanceled(rec.id),
      );
      if (saved.isEmpty) return;
      // Re-read: the download may have been canceled/deleted while we fetched.
      final cur = _records[rec.id];
      if (cur == null || cur.status == DownloadStatus.canceled) {
        for (final s in saved) {
          try {
            await File(s.path).delete();
          } catch (_) {}
        }
        return;
      }
      final updated = cur.copyWith(subtitles: saved);
      _put(updated);
      notifyListeners();
      if (updated.status == DownloadStatus.done) {
        await _publishExternalSubtitles(updated);
      }
    } catch (_) {
      /* no subtitles offline — non-fatal */
    }
  }

  /// Publish a public copy of saved subtitles so file-browser-launched players
  /// can discover them beside videos in Downloads. The private originals remain
  /// the app's playback/handoff source. WebVTT is converted only for the public
  /// copy because MX Player's local subtitle scanner expects common sidecar
  /// formats such as SRT.
  Future<void> _publishExternalSubtitles(DownloadRecord rec) async {
    if (!(Platform.isAndroid || Platform.isIOS) || isAppleTv) return;
    final current = _records[rec.id] ?? rec;
    if (current.status != DownloadStatus.done ||
        current.filePath == null ||
        !_publishingExternalSubtitles.add(current.id)) {
      return;
    }
    final processedPaths = current.subtitles.map((s) => s.path).toSet();

    Directory? stagingDir;
    try {
      final videoPath = current.filePath!;
      final privateStorage = await getApplicationDocumentsDirectory();
      final destination = externalSubtitleDestination(
        videoPath: videoPath,
        privateStorageRoot: privateStorage.path,
        locationUri: _downloadPrefs.locationUri,
      );
      if (destination == ExternalSubtitleDestination.privateStorage) {
        return;
      }
      // An iPhone has no shared Downloads folder, only one the user picked.
      if (Platform.isIOS &&
          destination != ExternalSubtitleDestination.besideVideo) {
        return;
      }
      final safTreeUri =
          externalSubtitleTreeUri(videoPath) ??
          (_downloadPrefs.locationUri?.startsWith('content://') == true
              ? _downloadPrefs.locationUri
              : null);
      if (destination == ExternalSubtitleDestination.safTree &&
          safTreeUri == null) {
        return;
      }
      final directory = '$_sharedDir/${_safe(current.showTitle)}';
      final temp = await getTemporaryDirectory();
      stagingDir = Directory(
        '${temp.path}/external_subtitles/${_safe(current.id)}',
      );
      await stagingDir.create(recursive: true);

      final duplicateLangs = <String, int>{};
      for (final subtitle in current.subtitles) {
        final safeLang = subtitle.lang.trim().replaceAll(
          RegExp(r'[^A-Za-z0-9_-]'),
          '_',
        );
        duplicateLangs[safeLang] = (duplicateLangs[safeLang] ?? 0) + 1;
      }
      final seenLangs = <String, int>{};

      for (final subtitle in current.subtitles) {
        if (subtitle.publicPath != null &&
            await _publicSubtitleExists(subtitle.publicPath!)) {
          continue;
        }
        final source = File(subtitle.path);
        if (!await source.exists()) continue;

        final safeLang = subtitle.lang.trim().replaceAll(
          RegExp(r'[^A-Za-z0-9_-]'),
          '_',
        );
        final index = (seenLangs[safeLang] ?? 0) + 1;
        seenLangs[safeLang] = index;
        final ext = publicSubtitleExtension(subtitle.path);
        var filename = externalSubtitleFileName(
          videoPath: videoPath,
          language: subtitle.lang,
          extension: ext,
        );
        if ((duplicateLangs[safeLang] ?? 0) > 1) {
          final dot = filename.lastIndexOf('.');
          filename =
              '${filename.substring(0, dot)}_$index${filename.substring(dot)}';
        }

        final staged = File('${stagingDir.path}/$filename');
        final sourceBytes = await source.readAsBytes();
        if (subtitle.path.toLowerCase().endsWith('.vtt')) {
          final converted = webVttToSrt(
            utf8.decode(sourceBytes, allowMalformed: true),
          );
          if (converted.isEmpty) continue;
          await staged.writeAsString(converted, flush: true);
        } else {
          await staged.writeAsBytes(sourceBytes, flush: true);
        }

        String? publicPath;
        if (destination == ExternalSubtitleDestination.besideVideo) {
          final target = File('${File(videoPath).parent.path}/$filename');
          try {
            if (await target.exists()) await target.delete();
            publicPath = (await staged.copy(target.path)).path;
          } catch (_) {}
        } else if (destination == ExternalSubtitleDestination.safTree) {
          publicPath = await _moveIntoTree(
            staged.path,
            await _showFolderIn(safTreeUri!, current.showTitle),
            filename,
            mimeType: _subtitleMimeType(ext),
          );
        } else {
          // Android assigns an indexed name when a MediaStore item with the
          // same name already exists. Remove it first so re-downloads keep one
          // predictable filename next to the episode.
          String? existing;
          try {
            existing = await _fileDownloader.pathInSharedStorage(
              staged.path,
              SharedStorage.downloads,
              directory: directory,
            );
          } catch (_) {}
          if (existing != null) {
            try {
              await _fileDownloader.uri.deleteFile(Uri.parse(existing));
            } catch (_) {}
          }

          publicPath = await _fileDownloader.moveFileToSharedStorage(
            staged.path,
            SharedStorage.downloads,
            directory: directory,
            mimeType: _subtitleMimeType(ext),
          );
        }
        if (publicPath == null) continue;

        // The record could have been deleted while MediaStore was writing.
        final latest = _records[current.id];
        if (latest == null || latest.status == DownloadStatus.canceled) {
          await _deleteMediaFile(publicPath);
          return;
        }
        final subtitles = latest.subtitles
            .map(
              (item) => item.path == subtitle.path
                  ? item.copyWith(publicPath: publicPath)
                  : item,
            )
            .toList();
        _put(latest.copyWith(subtitles: subtitles));
        notifyListeners();
      }
    } catch (e) {
      AppLogger.instance.log(
        '[download] could not publish subtitle sidecar: $e',
        level: 'W',
      );
    } finally {
      if (stagingDir != null) {
        try {
          if (await stagingDir.exists()) {
            await stagingDir.delete(recursive: true);
          }
        } catch (_) {}
      }
      _publishingExternalSubtitles.remove(rec.id);
    }

    // A subtitle fetch can finish while this publisher is waiting on storage.
    // It will see the in-flight guard and return, so pick up tracks added after
    // the snapshot without retrying a failed publication forever.
    final latest = _records[rec.id];
    if (latest != null &&
        latest.status == DownloadStatus.done &&
        latest.subtitles.any((s) => !processedPaths.contains(s.path))) {
      await _publishExternalSubtitles(latest);
    } else if (latest != null) {
      // Last, so the info file can name the public subtitles too.
      unawaited(_infoWriter?.writeVideo(latest));
    }
  }

  Future<bool> _publicSubtitleExists(String path) async {
    try {
      if (isUriPath(path)) return await _documentExists(path);
      return await File(path).exists();
    } catch (_) {
      return false;
    }
  }

  String _subtitleMimeType(String extension) => switch (extension) {
    '.srt' => 'application/x-subrip',
    '.vtt' => 'text/vtt',
    '.ass' || '.ssa' => 'text/x-ssa',
    _ => 'application/octet-stream',
  };

  // ── Controls ───────────────────────────────────────────────────────────────

  Future<void> pause(DownloadRecord rec) async {
    final current = _records[rec.id];
    if (current == null ||
        !current.isActive ||
        current.status == DownloadStatus.finalizing)
      return;
    if (rec.isTorrent) {
      try {
        await _torrentSvc.pause(rec.id);
      } catch (_) {}
      _put(current.copyWith(status: DownloadStatus.paused));
      notifyListeners();
      return;
    }
    final task = _tasks[rec.id];
    if (task != null) {
      if (_mp4Queue.waiting.unorderedElements.contains(task)) {
        await _mp4Queue.pauseAll(tasks: [task]);
        _put(current.copyWith(status: DownloadStatus.paused));
        notifyListeners();
      } else {
        await _fileDownloader.pause(task);
      }
      return;
    }
    final journal = await DownloadService.jobJournal();
    final job = await journal.job(rec.id);
    if (job == null || _isCanceled(rec.id)) return;
    await journal.save({...job, 'paused': true});
    if (_isCanceled(rec.id)) {
      await journal.remove(rec.id);
      return;
    }
    _put((_records[rec.id] ?? current).copyWith(status: DownloadStatus.paused));
    DownloadService.instance.invoke('pause', {'id': rec.id});
    notifyListeners();
  }

  Future<void> resume(DownloadRecord rec) async {
    if (rec.isTorrent) {
      try {
        await _torrentSvc.resume(rec.id);
      } catch (_) {}
      _put(rec.copyWith(status: DownloadStatus.downloading));
      notifyListeners();
      return;
    }
    final task = _tasks[rec.id];
    if (task != null) {
      final waiting = _mp4Queue.waiting.unorderedElements.contains(task);
      if (waiting || !await _fileDownloader.resume(task)) {
        if (_isCanceled(rec.id)) return;
        _put(rec.copyWith(status: DownloadStatus.queued));
        notifyListeners();
        if (waiting) {
          await _mp4Queue.resumeAll(tasks: [task]);
        } else {
          _mp4Queue.add(task);
        }
      }
      return;
    }
    final journal = await DownloadService.jobJournal();
    final job = await journal.job(rec.id);
    if (_isCanceled(rec.id)) return;
    if (job != null) {
      await journal.save({...job, 'paused': false});
      if (_isCanceled(rec.id)) {
        await journal.remove(rec.id);
        return;
      }
      _put(rec.copyWith(status: DownloadStatus.queued));
      notifyListeners();
      await reconcileBackgroundResults();
    } else {
      await _resolveAndEnqueue(rec.copyWith(status: DownloadStatus.queued));
    }
  }

  /// Re-download a failed record from scratch: forget any stale mirror list,
  /// clear the error, and resolve a fresh source. No-op for done/active
  /// downloads and for torrents (those are re-added from the detail screen).
  Future<void> retry(DownloadRecord rec) async {
    if (rec.isTorrent || rec.status == DownloadStatus.done || rec.isActive) {
      return;
    }
    _candidates.remove(rec.id); // resolve fresh mirrors
    await _resolveAndEnqueue(
      rec.copyWith(status: DownloadStatus.queued, error: () => null),
    );
  }

  Future<void> cancel(DownloadRecord rec) async {
    _candidates.remove(rec.id); // user stopped it — don't auto-advance mirrors
    // Mark canceled FIRST so any in-flight resolve/update sees it and bails
    // (otherwise a resolve finishing after cancel would re-enqueue, leaving the
    // tile stuck "loading" despite saying canceled).
    _put(rec.copyWith(status: DownloadStatus.canceled, progress: 0));
    notifyListeners();
    if (rec.isTorrent) {
      try {
        await _torrentSvc.cancel(rec.id);
      } catch (_) {}
      torrentProgress.remove(rec.id);
      _tasks.remove(rec.id);
      return;
    }
    _mp4Queue.removeTasksWithIds([rec.id]); // drop it if still waiting in line
    await _forgetDirectJob(rec.id);
    try {
      await _fileDownloader.cancelTaskWithId(
        rec.id,
      ); // direct-file task (if enqueued/running)
    } catch (_) {}
    if (!isAppleTv) {
      try {
        await (await DownloadService.jobJournal()).remove(rec.id);
      } catch (_) {}
      try {
        DownloadService.instance.invoke('cancel', {
          'id': rec.id,
        }); // HLS job (if any)
      } catch (_) {}
    }
    _tasks.remove(rec.id);
  }

  bool _isCanceled(String id) =>
      _records[id]?.status == DownloadStatus.canceled ||
      !_records.containsKey(id); // deleted

  /// Cancel (if active) and forget the record + delete the saved file.
  Future<void> delete(DownloadRecord rec) async {
    _candidates.remove(rec.id);
    final current = _records[rec.id];
    if (current != null && current.status != DownloadStatus.canceled) {
      // Stop late callbacks/resolvers before cleanup awaits give them a chance
      // to persist progress or completion over the delete operation.
      _put(current.copyWith(status: DownloadStatus.canceled, progress: 0));
      notifyListeners();
    }
    if (rec.isTorrent) {
      try {
        await _torrentSvc.cancel(rec.id);
      } catch (_) {}
      torrentProgress.remove(rec.id);
    }
    _mp4Queue.removeTasksWithIds([rec.id]);
    await _forgetDirectJob(rec.id);
    try {
      await _fileDownloader.cancelTaskWithId(rec.id);
    } catch (_) {}
    if (!isAppleTv) {
      try {
        await (await DownloadService.jobJournal()).remove(rec.id);
      } catch (_) {}
      try {
        DownloadService.instance.invoke('cancel', {
          'id': rec.id,
        }); // stop HLS job
      } catch (_) {}
    }
    _tasks.remove(rec.id);
    final siblings = _records.values.where(
      (r) => r.id != rec.id && r.showTitle == rec.showTitle,
    );
    unawaited(
      _infoWriter?.remove(
        rec.id,
        rec.filePath,
        unusedArt: {?rec.cover, ?rec.episodeThumbnail}.difference({
          for (final r in siblings) ...{?r.cover, ?r.episodeThumbnail},
        }),
      ),
    );
    // Remove any saved subtitle sidecar files too.
    for (final s in rec.subtitles) {
      try {
        final f = File(s.path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
      if (s.publicPath != null) await _deleteMediaFile(s.publicPath);
    }
    // Delete the actual media file on disk. Two cases:
    //  • SAF custom folder → a content:// URI, removed via UriUtils.
    //  • Default download (public Download/Zangetsu) → a plain file path the
    //    app owns. Previously ONLY the content:// case was handled, so default
    //    downloads left the file on disk (the "still in the folder" bug). Delete
    //    it directly; if scoped storage blocks the raw delete, fall back to the
    //    plugin's native (MediaStore-aware) delete. Then drop the empty show dir.
    await _deleteMediaFile(rec.filePath);
    // A re-download that never finished leaves the file it was going to
    // replace pointed at here; it has no other owner, so it goes too.
    if (rec.supersededPath != rec.filePath) {
      await _deleteMediaFile(rec.supersededPath);
    }
    _records.remove(rec.id);
    await _box.delete(rec.id);
    notifyListeners();
  }

  /// Delete every download in [recs] — a whole show group in one go. Cancels
  /// active ones, removes the records + files. Best-effort per item (one
  /// failure never blocks the rest); snapshots first since [delete] mutates the
  /// record map as it goes.
  Future<void> deleteAll(Iterable<DownloadRecord> recs) async {
    for (final r in recs.toList()) {
      try {
        await delete(r);
      } catch (_) {}
    }
    notifyListeners();
  }

  static const MethodChannel _deviceChannel = MethodChannel(
    'com.spyou.watch_app/device',
  );

  /// Does a SAF `content://` download still exist? Checked natively via
  /// DocumentFile (Dart can't stat a content:// URI). Returns true on any
  /// uncertainty so a valid download is never wrongly pruned.
  Future<bool> _documentExists(String uri) async {
    try {
      final r = await _deviceChannel.invokeMethod<bool>('documentExists', {
        'uri': uri,
      });
      return r ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Byte size of a SAF content:// document (-1 if unknown), via native
  /// DocumentFile — Dart can't stat a content:// URI.
  Future<int> _documentSize(String uri) async {
    try {
      final r = await _deviceChannel.invokeMethod<int>('documentSize', {
        'uri': uri,
      });
      return r ?? -1;
    } catch (_) {
      return -1;
    }
  }

  /// Move a finished local file into a user-picked SAF tree (via native
  /// DocumentFile — works without a foreground activity). Returns the new
  /// content:// URI, or null on failure so the caller keeps the local path.
  /// A folder named after the show inside the user's picked folder, made on
  /// demand and reused for every later episode. Falls back to the picked folder
  /// itself if the provider refuses, so a download is never lost to this.
  Future<String> _showFolderIn(String treeUri, String showTitle) async {
    try {
      final dir = await _fileDownloader.uri.createDirectory(
        Uri.parse(treeUri),
        _safe(showTitle),
      );
      return dir.toString();
    } catch (_) {
      return treeUri;
    }
  }

  Future<String?> _moveIntoTree(
    String localPath,
    String treeUri,
    String filename, {
    String mimeType = 'video/mp4',
  }) async {
    try {
      return await _deviceChannel.invokeMethod<String>('moveIntoTree', {
        'localPath': localPath,
        'treeUri': treeUri,
        'filename': filename,
        'mimeType': mimeType,
      });
    } catch (_) {
      return null;
    }
  }

  /// Reconcile the list with disk: drop `done` records whose file was removed
  /// OUTSIDE the app (a file manager), so the UI can't show phantom downloads.
  /// Handles BOTH default downloads (plain file path — a cheap `exists` syscall)
  /// and custom-folder SAF downloads (content:// — via native DocumentFile).
  /// Skips in-flight records; emits a single [notifyListeners] if anything went.
  // ponytail: deliberately reads ONLY rec.filePath — never DownloadPrefs, and
  // never moves a file. That is what makes flipping keepPrivate safe for a user
  // with 20 finished public downloads: their records still stat true and
  // survive untouched. Do NOT "improve" this by consulting keepPrivate here to
  // migrate them. Relocating existing files needs per-file copy, progress,
  // failure rollback and record rewriting; it is a separate feature, and the
  // toggle says "applies to new downloads" for exactly this reason.
  Future<void> pruneMissing() async {
    final gone = <String>[];
    // Downloads that finished before the size was recorded on completion. They
    // sat at "0 B" forever and dragged the storage total down with them, so
    // measure them here — this already stats every file, so it costs nothing
    // extra. Collected and applied after the loop rather than written inline,
    // to avoid mutating the map being iterated.
    final measured = <DownloadRecord>[];
    for (final rec in _records.values) {
      if (rec.status != DownloadStatus.done) continue;
      final fp = rec.filePath;
      if (fp == null || fp.isEmpty) continue;
      try {
        if (isUriPath(fp)) {
          if (!await _documentExists(fp)) gone.add(rec.id);
          continue;
        }
        final f = File(fp);
        if (await f.exists()) {
          if (rec.bytesTotal <= 0) {
            final len = await sizeOf(fp);
            if (len != null) measured.add(rec.copyWith(bytesTotal: len));
          }
          continue; // file present → keep
        }
        if (Platform.isIOS && inPickedFolderIos(fp)) {
          if (await deletedFromPickedFolder(fp)) gone.add(rec.id);
          continue;
        }
        // Storage is "available" if ANY ancestor dir still exists (walk up), so
        // a missing file means it was deleted — not that the volume is unmounted.
        var storageOk = false;
        var d = f.parent;
        for (var i = 0; i < 8; i++) {
          if (await d.exists()) {
            storageOk = true;
            break;
          }
          final up = d.parent;
          if (up.path == d.path) break;
          d = up;
        }
        if (storageOk) gone.add(rec.id);
      } catch (_) {}
    }
    if (measured.isNotEmpty) {
      for (final rec in measured) {
        _put(rec);
      }
      notifyListeners();
    }
    if (gone.isEmpty) return;
    for (final id in gone) {
      _records.remove(id);
      _candidates.remove(id);
      _tasks.remove(id);
      await _box.delete(id);
    }
    notifyListeners();
  }

  // ── Update stream ──────────────────────────────────────────────────────────

  String _notificationSubtitle(DownloadRecord record) => [
    [
      if (record.episodeSeason case final season?)
        'S${season.toString().padLeft(2, '0')}',
      if (record.episodeNumber case final episode?)
        'E${episode.toInt().toString().padLeft(2, '0')}',
    ].join(' '),
    record.quality,
  ].where((part) => part.isNotEmpty).join(' · ');

  Future<void> _onUpdate(TaskUpdate update) async {
    final id = update.task.taskId;
    final rec = _records[id];
    if (rec == null) return;
    // Ignore late updates for a download the user canceled/deleted, so a
    // trailing progress/running event can't flip it back to "downloading".
    if (rec.status == DownloadStatus.canceled ||
        rec.status == DownloadStatus.done ||
        _directFinalizing.contains(id))
      return;
    final currentTask = _tasks[id];
    if (currentTask != null &&
        currentTask.creationTime.millisecondsSinceEpoch !=
            update.task.creationTime.millisecondsSinceEpoch)
      return;

    if (update is TaskProgressUpdate) {
      if (rec.status == DownloadStatus.paused) return;
      if (update.progress >= 0) {
        liveStats[id] = (
          bytes: update.expectedFileSize > 0
              ? (update.expectedFileSize * update.progress).round()
              : 0,
          speed: update.networkSpeed > 0 ? update.networkSpeed * 1000000 : 0,
        );
        final now = DateTime.now().millisecondsSinceEpoch;
        if (now - (_directNotificationAt[id] ?? 0) >= 900) {
          _directNotificationAt[id] = now;
          DownloadService.observe({
            'id': id,
            'status': 'progress',
            'title': rec.showTitle,
            'subtitle': _notificationSubtitle(rec),
            'progress': update.progress,
            if (update.expectedFileSize > 0) ...{
              'total': update.expectedFileSize,
              'bytes': (update.expectedFileSize * update.progress).round(),
            },
            if (update.networkSpeed > 0) 'speed': update.networkSpeed * 1000000,
          });
        }
        _put(
          rec.copyWith(
            status: DownloadStatus.downloading,
            progress: update.progress,
            bytesTotal: update.expectedFileSize > 0
                ? update.expectedFileSize
                : null,
          ),
        );
        notifyListeners();
      }
      return;
    }

    if (update is TaskStatusUpdate) {
      if (update.status.isFinalState) _directNotificationAt.remove(id);
      DownloadService.observe({
        'id': id,
        'title': rec.showTitle,
        'subtitle': _notificationSubtitle(rec),
        'status': switch (update.status) {
          TaskStatus.enqueued => 'queued',
          TaskStatus.running => 'downloading',
          TaskStatus.paused => 'paused',
          TaskStatus.complete => 'finalizing',
          TaskStatus.canceled => 'canceled',
          TaskStatus.notFound || TaskStatus.failed => 'done',
          TaskStatus.waitingToRetry => 'retrying',
        },
      });
      switch (update.status) {
        case TaskStatus.enqueued:
          _put(rec.copyWith(status: DownloadStatus.queued));
        case TaskStatus.running:
          _put(rec.copyWith(status: DownloadStatus.downloading));
        case TaskStatus.paused:
          _put(rec.copyWith(status: DownloadStatus.paused));
        case TaskStatus.complete:
          if (update.task case final DownloadTask task) {
            _directFinalizing.add(id);
            _put(rec.copyWith(status: DownloadStatus.finalizing));
            notifyListeners();
            try {
              await _finish(rec, task, update.mimeType);
            } finally {
              _directFinalizing.remove(id);
              DownloadService.observe({'id': id, 'status': 'done'});
              if (_tasks[id]?.creationTime.millisecondsSinceEpoch ==
                  task.creationTime.millisecondsSinceEpoch) {
                await _forgetDirectJob(id);
              }
            }
          }
        case TaskStatus.canceled:
          _put(rec.copyWith(status: DownloadStatus.canceled));
        case TaskStatus.notFound:
        case TaskStatus.failed:
          await _forgetDirectJob(id);
          AppLogger.instance.log(
            '[download.lifecycle] $id direct transfer ${update.status.name}',
            level: 'E',
          );
          if (await _tryNext(rec)) return; // fall through to the next mirror
          _put(
            rec.copyWith(
              status: DownloadStatus.failed,
              error: () => 'Download failed',
            ),
          );
        case TaskStatus.waitingToRetry:
          _put(rec.copyWith(status: DownloadStatus.retrying));
      }
      notifyListeners();
    }
  }

  Future<void> _finish(
    DownloadRecord rec,
    DownloadTask task,
    String? mimeType,
  ) async {
    String? path;

    if (task is UriDownloadTask) {
      // Custom-folder download: the file streamed straight into the user's
      // picked SAF folder, so it's already published as a content:// URI.
      path = task.fileUri?.toString();
      if (path == null) {
        if (await _tryNext(rec)) return;
        _put(
          rec.copyWith(
            status: DownloadStatus.failed,
            error: () => "Couldn't save to the chosen folder",
          ),
        );
        notifyListeners();
        return;
      }
      // Same content-guard as the default path, but via a native size check
      // (Dart can't stat content://). A tiny file is a stub, NOT a video — e.g.
      // MovieBox streams DASH and hands back a ~95 KB `.mpd` manifest. Bin it and
      // try the next mirror; only reject on a CONFIDENT small size (>0), so an
      // unknown size (-1) never discards a real download.
      final size = await _documentSize(path);
      if (size > 0 && size < 524288) {
        try {
          await _fileDownloader.uri.deleteFile(Uri.parse(path));
        } catch (_) {}
        if (await _tryNext(rec)) return;
        _put(
          rec.copyWith(
            status: DownloadStatus.failed,
            error: () =>
                "This source can't be downloaded (stream-only / DASH) — "
                'try a different server',
          ),
        );
        notifyListeners();
        return;
      }
    } else {
      // Content guard: if the server handed back a web/landing page instead of
      // a video (the 4khdhub HubCloud/gamerxyt case), don't keep it.
      final mt = (mimeType ?? '').toLowerCase();
      final looksHtml = mt.contains('html') || mt.startsWith('text/');
      int size = 0;
      try {
        final f = File(await task.filePath());
        if (await f.exists()) size = await f.length();
        if (looksHtml || (size > 0 && size < 524288)) {
          // <512KB or HTML → not a real video file; bin it and try the next
          // mirror before giving up.
          if (await f.exists()) await f.delete();
          if (await _tryNext(rec)) return;
          _put(
            rec.copyWith(
              status: DownloadStatus.failed,
              error: () =>
                  'That server returned a web page, not a video — '
                  'try a different server',
            ),
          );
          return;
        }
      } catch (_) {}

      final subDir = '$_sharedDir/${_safe(rec.showTitle)}';
      final dest = videoDestination(
        keepPrivate: _downloadPrefs.keepPrivate,
        locationUri: _downloadPrefs.locationUri,
      );
      if (dest == VideoDestination.detectedVolume) {
        // Detected drive (USB/SSD/SD): move the file onto that volume.
        path = await _moveToVolume(
          await task.filePath(),
          _downloadPrefs.locationUri!,
          subDir,
        );
      } else if (dest == VideoDestination.publicDownloads) {
        try {
          path = await _fileDownloader.moveToSharedStorage(
            task,
            SharedStorage.downloads,
            directory: subDir,
          );
        } catch (_) {}
      }
      // privateStorage: the temp already lives in app-documents, so there is
      // nothing to move and `path` stays null. safTree is unreachable here — a
      // content:// location makes _enqueueTaskFor build a UriDownloadTask, and
      // that case returns earlier in this method. Either way the fallback below
      // adopts the private path, which is also the move-failure fallback.
      path ??= await task.filePath();
    }

    _candidates.remove(rec.id); // success — no more fallbacks needed
    await _markDone(rec, path);
  }

  // ── Helpers ──────────────────────────────────────────────────────────────

  /// Delete a downloaded media file. Two cases:
  ///  • SAF custom folder → a content:// URI, removed via UriUtils.
  ///  • Default download (public Download/Zangetsu) → a plain file path the
  ///    app owns. Previously ONLY the content:// case was handled, so default
  ///    downloads left the file on disk (the "still in the folder" bug). Delete
  ///    it directly; if scoped storage blocks the raw delete, fall back to the
  ///    plugin's native (MediaStore-aware) delete. Then drop the empty show dir.
  Future<void> _deleteMediaFile(String? fp) async {
    if (fp == null || fp.isEmpty) return;
    try {
      if (isUriPath(fp)) {
        await _fileDownloader.uri.deleteFile(Uri.parse(fp));
      } else {
        final f = File(fp);
        try {
          if (await f.exists()) await f.delete();
        } catch (_) {}
        if (await f.exists()) {
          try {
            await _fileDownloader.uri.deleteFile(f.uri);
          } catch (_) {}
        }
        try {
          final dir = f.parent;
          if (await dir.exists() && await dir.list().isEmpty) {
            await dir.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// Size of a finished download, or null to leave what's already recorded.
  ///
  /// Only the background_downloader path reports a size (via
  /// `expectedFileSize`), so HLS — which is fetched in-app and remuxed — always
  /// finished at 0 and the storage total under-counted every anime source.
  /// A content:// URI can't be stat'd, so those keep whatever they had.
  @visibleForTesting
  static Future<int?> sizeOf(String? path) async {
    if (path == null || path.isEmpty || isUriPath(path)) return null;
    try {
      final f = File(path);
      if (!await f.exists()) return null;
      final len = await f.length();
      return len > 0 ? len : null;
    } catch (_) {
      return null;
    }
  }

  /// Finish a download: record its real size, then clear out the file a
  /// previous download of the same episode left behind.
  ///
  /// The record id is source+show+episode with no quality or mirror in it, so
  /// re-downloading an episode at another quality overwrites the record and
  /// used to strand the old file — invisible to the app and a few hundred MB
  /// each. Deleted only once the replacement is safely on disk, so a failed
  /// re-download doesn't cost the copy that already worked.
  Future<void> _markDone(DownloadRecord rec, String? path) async {
    var latest = _records[rec.id];
    if (latest == null || latest.status == DownloadStatus.canceled) {
      await _deleteMediaFile(path);
      return;
    }
    final bytesTotal = latest.bytesTotal > 0 ? null : await sizeOf(path);
    latest = _records[rec.id];
    if (latest == null || latest.status == DownloadStatus.canceled) {
      await _deleteMediaFile(path);
      return;
    }
    final done = latest.copyWith(
      status: DownloadStatus.done,
      progress: 1,
      filePath: () => path,
      bytesTotal: bytesTotal,
      supersededPath: () => null,
    );
    _put(done);
    await _publishExternalSubtitles(done);
    final superseded = rec.supersededPath;
    if (superseded != null && superseded.isNotEmpty && superseded != path) {
      await _deleteMediaFile(superseded);
    }
  }

  static const _iosActivity = MethodChannel('zangetsu/download_activity');
  final _iosActivityAt = <String, int>{};

  Future<void> _observeIosActivity(DownloadRecord rec) async {
    try {
      await _iosActivity.invokeMethod<void>('observe', {
        'id': rec.id,
        'title': rec.showTitle,
        'subtitle': _notificationSubtitle(rec),
        'status': rec.status.name,
        'progress': rec.progress,
      });
    } on MissingPluginException {
      // Older builds and Apple TV do not expose ActivityKit.
    } on PlatformException {
      // The download must not depend on notification delivery.
    }
  }

  void _put(DownloadRecord rec) {
    final previous = _records[rec.id];
    _records[rec.id] = rec;
    _box.put(rec.id, rec.toMap());
    if (!Platform.isIOS || isAppleTv) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (previous?.status != rec.status ||
        now - (_iosActivityAt[rec.id] ?? 0) >= 2000) {
      if (rec.isActive) {
        _iosActivityAt[rec.id] = now;
      } else {
        _iosActivityAt.remove(rec.id);
      }
      unawaited(_observeIosActivity(rec));
    }
  }

  /// Deterministic record id. Includes the SHOW id because providers like
  /// AllAnime reuse episode ids ('sub:1', 'sub:2', …) across every show — so
  /// without the show id, episode 1 of one anime collides with episode 1 of
  /// another and the second download gets skipped.
  String _idFor(String sourceId, String showId, String episodeId) =>
      _safe('${sourceId}_${showId}_$episodeId');

  static String _safe(String s) =>
      s.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');

  /// File extension (incl. dot) from a url path, defaulting to .mp4.
  static String _ext(String url) {
    final path = (Uri.tryParse(url)?.path ?? url).toLowerCase();
    for (final e in const ['.mp4', '.mkv', '.webm', '.mov', '.m4v']) {
      if (path.endsWith(e)) return e;
    }
    return '.mp4';
  }

  /// HLS sources route through the in-app segment downloader; everything else
  /// through background_downloader.
  static bool _isHls(VideoSource s) {
    if (s.container == SourceContainer.hls) return true;
    return (Uri.tryParse(s.url)?.path ?? s.url).toLowerCase().endsWith('.m3u8');
  }

  /// A DASH manifest — a few KB of XML listing where the video lives, not the
  /// video. There is no DASH segment downloader here (HLS has one), so these
  /// can never produce a file.
  ///
  /// Worth spotting BEFORE downloading: without this the manifest is fetched
  /// as if it were the episode, and only the "under 512KB isn't a video" guard
  /// catches it — after a request, a write and a delete, per server, on a
  /// source where every server is DASH.
  static bool isDash(VideoSource s) =>
      (Uri.tryParse(s.url)?.path ?? s.url).toLowerCase().endsWith('.mpd');

  /// Torrent (magnet/.torrent) sources route through the native torrent
  /// download engine — a distinct branch that never touches the HTTP/HLS paths.
  @visibleForTesting
  static bool isTorrentSource(VideoSource s) =>
      s.container == SourceContainer.torrent;

  Future<void> _startTorrentDownload(
    DownloadRecord rec,
    VideoSource source,
  ) async {
    _put(rec.copyWith(isTorrent: true, status: DownloadStatus.downloading));
    notifyListeners();
    try {
      // Torrent save-to-folder is SAF-only; a detected-drive (plain path) choice
      // isn't wired through the native torrent side yet, so fall back to default.
      final loc = _downloadPrefs.locationUri;
      await _torrentSvc.enqueue(
        rec.id,
        source.url,
        saveTreeUri: loc != null && isUriPath(loc) ? loc : null,
        allowMobileData: TorrentPrefs().allowMobileData,
      );
    } catch (e) {
      if (_isCanceled(rec.id)) return;
      final wifi = e is PlatformException && e.code == 'wifi_only';
      AppLogger.instance.log(
        'torrent download start failed (${rec.showTitle}): $e',
        level: 'E',
      );
      _put(
        rec.copyWith(
          status: DownloadStatus.failed,
          error: () => wifi
              ? 'Torrents are set to Wi-Fi only (Settings › Torrents).'
              : 'Torrent download failed to start.',
        ),
      );
      notifyListeners();
    }
  }

  static int _height(VideoSource s) {
    final m = RegExp(r'(\d{3,4})').firstMatch(s.quality ?? '');
    return m == null ? 0 : int.parse(m.group(1)!);
  }

  /// All sources (HLS + direct, both downloadable now) ordered for the requested
  /// quality. 'best' = highest first; otherwise by CLOSENESS to the requested
  /// height (so 360p gets the smallest file) — ties go to the higher quality.
  /// The full ordered list doubles as the try-next fallback.
  static List<VideoSource> _ranked(
    List<VideoSource> sources,
    String quality, {
    required String category,
  }) {
    // Drop what cannot become a file at all, rather than finding out by
    // downloading it.
    final byCategory = sourcesForDownloadCategory(sources, category);
    final list = List<VideoSource>.from(byCategory.where((s) => !isDash(s)));
    if (list.isEmpty) return const [];
    if (quality == 'best') {
      list.sort((a, b) => _height(b).compareTo(_height(a)));
      return list;
    }
    final want = int.tryParse(
      RegExp(r'(\d{3,4})').firstMatch(quality)?.group(1) ?? '',
    );
    if (want == null) {
      list.sort((a, b) => _height(b).compareTo(_height(a)));
      return list;
    }
    list.sort((a, b) {
      final da = (_height(a) - want).abs();
      final db = (_height(b) - want).abs();
      if (da != db) return da.compareTo(db); // closest to requested first
      return _height(b).compareTo(_height(a)); // tie → higher quality
    });
    return list;
  }
}
