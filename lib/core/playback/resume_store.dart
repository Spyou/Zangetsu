import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';
import 'package:watch_app/core/hive/hive_key.dart';

import '../privacy/incognito_mode.dart';
import '../profiles/profile_scope.dart';

/// A saved playback position for one episode.
class ResumeMark {
  ResumeMark({
    required this.position,
    required this.duration,
    this.markedWatched = false,
  });
  final Duration position;
  final Duration duration;

  /// Set by hand from the episode list rather than inferred from playback.
  /// Stored separately instead of faking a position: a made-up duration would
  /// report a bogus progress fraction, and there'd be no way to tell a manual
  /// mark from a genuinely finished episode when unmarking.
  final bool markedWatched;

  /// Treat as watched when within the last ~8% of the runtime.
  bool get finished =>
      markedWatched ||
      (duration.inMilliseconds > 0 &&
          position.inMilliseconds >= duration.inMilliseconds * 0.92);
}

/// Hive-backed per-(sourceId, episodeId) resume positions.
class ResumeStore {
  ResumeStore({String? Function()? currentProfileId, this.onEpisodeFinished})
    : _currentProfileId = currentProfileId;

  /// Called once, the moment an episode first plays through to the end (never
  /// for hand-marked ones). Feeds the Stats activity log.
  final void Function(Duration duration)? onEpisodeFinished;

  final String? Function()? _currentProfileId;
  String get _profileId => _currentProfileId?.call() ?? kDefaultProfileId;

  static const String boxName = 'resume_positions';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely<Map>(boxName);
    }
  }

  Box<Map> get _box => Hive.box<Map>(boxName);

  // Key includes the SHOW because providers like 4khdhub reuse episode ids
  // ('S1E3', …) across every title — without it, one show's resume position
  // collides with another's.
  String _key(String sourceId, String showId, String episodeId) =>
      profileScopedKey(_profileId, hiveKey('$sourceId::$showId::$episodeId'));

  Future<void> save(
    String sourceId,
    String showId,
    String episodeId,
    Duration position,
    Duration duration,
  ) async {
    if (IncognitoMode.on) return; // incognito: don't remember playback position
    final key = _key(sourceId, showId, episodeId);
    final prev = _box.get(key);
    final manuallyWatched = prev?['markedWatched'] == true;
    final wasFinished = _playedThrough(
      (prev?['positionMs'] as num?)?.toInt() ?? 0,
      (prev?['durationMs'] as num?)?.toInt() ?? 0,
    );
    await _box.put(key, {
      'positionMs': position.inMilliseconds,
      'durationMs': duration.inMilliseconds,
      if (manuallyWatched) 'markedWatched': true,
    });
    if (!manuallyWatched &&
        !wasFinished &&
        _playedThrough(position.inMilliseconds, duration.inMilliseconds)) {
      onEpisodeFinished?.call(duration);
    }
    // Logged because its ABSENCE is the interesting case. The flush runs from
    // the player's dispose(), so when Android kills the app straight out of
    // picture-in-picture it never happens and the position is silently lost —
    // a complaint that could not be checked in a shared log, because a write
    // that did happen left no more trace than one that did not.
    debugPrint(
      '[resume] saved ${position.inSeconds}s/${duration.inSeconds}s '
      '· $sourceId $episodeId',
    );
  }

  /// Episodes this profile played to the end. Hand-marked ones don't count,
  /// so the stats can't be pumped by marking a whole season watched.
  int finishedCount() {
    if (!Hive.isBoxOpen(boxName)) return 0;
    var n = 0;
    for (final key in _box.keys) {
      if (!profileOwnsKey(key, _profileId)) continue;
      final m = _box.get(key);
      if (m == null || m['markedWatched'] == true) continue;
      final dur = (m['durationMs'] as num?)?.toInt() ?? 0;
      final pos = (m['positionMs'] as num?)?.toInt() ?? 0;
      if (_playedThrough(pos, dur)) n++;
    }
    return n;
  }

  /// `sourceId::showId` of every title with at least one finished episode.
  /// Keys too long to read back (hashed) are skipped.
  Set<String> finishedShowKeys() {
    if (!Hive.isBoxOpen(boxName)) return {};
    final prefix = _profileId == kDefaultProfileId
        ? ''
        : profileScopePrefix(_profileId);
    final out = <String>{};
    for (final key in _box.keys) {
      if (!profileOwnsKey(key, _profileId)) continue;
      final m = _box.get(key);
      if (m == null ||
          m['markedWatched'] == true ||
          !_playedThrough(
            (m['positionMs'] as num?)?.toInt() ?? 0,
            (m['durationMs'] as num?)?.toInt() ?? 0,
          )) {
        continue;
      }
      final parts = (key as String).substring(prefix.length).split('::');
      if (parts.length >= 3) out.add('${parts[0]}::${parts[1]}');
    }
    return out;
  }

  /// Total runtime of those same episodes, in milliseconds.
  int finishedWatchedMs() {
    if (!Hive.isBoxOpen(boxName)) return 0;
    var total = 0;
    for (final key in _box.keys) {
      if (!profileOwnsKey(key, _profileId)) continue;
      final m = _box.get(key);
      if (m == null || m['markedWatched'] == true) continue;
      final dur = (m['durationMs'] as num?)?.toInt() ?? 0;
      final pos = (m['positionMs'] as num?)?.toInt() ?? 0;
      if (_playedThrough(pos, dur)) total += dur;
    }
    return total;
  }

  /// A 1 minute floor: a bogus 1 ms "duration" can't count as an episode.
  static bool _playedThrough(int posMs, int durMs) =>
      durMs >= 60000 && posMs >= durMs * 0.92;

  ResumeMark? get(String sourceId, String showId, String episodeId) {
    final raw = _box.get(_key(sourceId, showId, episodeId));
    if (raw == null) return null;
    final m = Map<String, dynamic>.from(raw);
    return ResumeMark(
      position: Duration(milliseconds: (m['positionMs'] as num?)?.toInt() ?? 0),
      duration: Duration(milliseconds: (m['durationMs'] as num?)?.toInt() ?? 0),
      // Absent on every mark written before this existed, which is the whole
      // point of defaulting it: an old mark keeps being judged by position.
      markedWatched: m['markedWatched'] == true,
    );
  }

  /// Mark an episode watched (or not) by hand, from the episode list.
  ///
  /// Unmarking drops the row entirely rather than clearing the flag: "not
  /// watched" and "watched 4 minutes in" are different states, and keeping a
  /// stale position would leave the episode showing a progress bar it no
  /// longer deserves.
  Future<void> setWatched(
    String sourceId,
    String showId,
    String episodeId, {
    required bool watched,
  }) async {
    final key = _key(sourceId, showId, episodeId);
    if (!watched) {
      await _box.delete(key);
      return;
    }
    final raw = _box.get(key);
    final m = raw == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(raw);
    await _box.put(key, {
      // Position and duration are left as they were — a half-watched episode
      // marked watched keeps its real numbers, so unmarking it later doesn't
      // invent a position it never had.
      'positionMs': (m['positionMs'] as num?)?.toInt() ?? 0,
      'durationMs': (m['durationMs'] as num?)?.toInt() ?? 0,
      'markedWatched': true,
    });
  }
}
