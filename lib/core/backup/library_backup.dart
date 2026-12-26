import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/hive_key.dart';

/// Backs up the user's library — My List, watch history, manga/novel reading
/// progress, episode positions, tracker match fixes, per-title reader settings
/// and the daily stats — and merges it back in on restore. Never deletes:
/// My List and the reading boxes merge by union (existing entries win),
/// watch history keeps whichever side was updated more recently.
class LibraryBackup {
  static const _myListBox = 'my_list';
  // Was 'history' — no box by that name is ever opened anywhere in the app,
  // so this silently backed up nothing. The real Continue Watching box is
  // 'watch_history' (see WatchHistory.boxName).
  static const _historyBox = 'watch_history';
  static const _readHistoryBox = 'read_history';
  static const _readPositionsBox = 'read_positions';
  static const _listStatusBox = 'list_status';
  static const _resumeBox = 'resume_positions';
  static const _trackerBindingsBox = 'tracker_bindings';
  static const _readerOverridesBox = 'reader_overrides';
  static const _statsBox = 'stats_activity';

  Map<String, dynamic> build() => {
    'myList': _dump(_myListBox),
    'history': _dump(_historyBox),
    'profileMyList': _dumpProfileRows(_myListBox),
    'profileHistory': _dumpProfileRows(_historyBox),
    'readHistory': _dumpKeyed(_readHistoryBox, asMap: true),
    'readPositions': _withoutLocal(_readPositionsBox, asMap: true),
    'listStatus': _dumpKeyed(_listStatusBox, asMap: false),
    'resumePositions': _withoutLocal(_resumeBox, asMap: true),
    'trackerBindings': _dumpKeyed(_trackerBindingsBox, asMap: false),
    'readerOverrides': _withoutLocal(_readerOverridesBox, asMap: false),
    'statsActivity': _dumpKeyed(_statsBox, asMap: false),
  };

  /// Anything about the user's own files only means something on this phone.
  Map<String, dynamic> _withoutLocal(String box, {required bool asMap}) => {
    for (final e in _dumpKeyed(box, asMap: asMap).entries)
      if (!RegExp(r'(^|:)local:(file|manga|novel)').hasMatch(e.key))
        e.key: e.value,
  };

  List<Map<String, dynamic>> _dump(String box) {
    if (!Hive.isBoxOpen(box)) return const [];
    final b = Hive.box<Map>(box);
    return [
      for (final key in b.keys)
        if (!key.toString().startsWith('p:'))
          Map<String, dynamic>.from(b.get(key) ?? const {}),
    ];
  }

  /// My List and watch-history records do not carry their Hive keys, unlike
  /// reading progress. Keep profile-scoped keys beside the legacy payload so
  /// restore cannot accidentally merge a private profile into the default.
  Map<String, dynamic> _dumpProfileRows(String box) {
    if (!Hive.isBoxOpen(box)) return const {};
    final b = Hive.box<Map>(box);
    return {
      for (final key in b.keys)
        if (key.toString().startsWith('p:'))
          key.toString(): Map<String, dynamic>.from(b.get(key) ?? const {}),
    };
  }

  /// Dumps [box] as a `{hiveKey: value}` map instead of a values list — for
  /// boxes whose stored VALUE doesn't carry its own key back (read_positions'
  /// value is bare `{pos, total}`; list_status' value is a bare status-name
  /// string), unlike [_dump]'s boxes where the key is rebuilt from fields
  /// inside the value on merge. [asMap] must match how the box was actually
  /// opened elsewhere (Box<Map> vs the untyped Box list_status uses) — Hive
  /// throws if you reopen a box under a different type parameter.
  Map<String, dynamic> _dumpKeyed(String box, {required bool asMap}) {
    if (!Hive.isBoxOpen(box)) return const {};
    if (asMap) {
      final b = Hive.box<Map>(box);
      return {
        for (final k in b.keys)
          k.toString(): Map<String, dynamic>.from(b.get(k) ?? const {}),
      };
    }
    final b = Hive.box(box);
    return {for (final k in b.keys) k.toString(): b.get(k)};
  }

  Future<void> merge(Map<String, dynamic> data) async {
    if (Hive.isBoxOpen(_myListBox)) {
      final box = Hive.box<Map>(_myListBox);
      for (final raw in (data['myList'] as List? ?? const [])) {
        final m = Map<String, dynamic>.from(raw as Map);
        final key = hiveKey('${m['sourceId']}::${m['id']}');
        if (!box.containsKey(key)) {
          await box.put(key, m); // union, never overwrite
        }
      }
    }
    if (Hive.isBoxOpen(_historyBox)) {
      final box = Hive.box<Map>(_historyBox);
      for (final raw in (data['history'] as List? ?? const [])) {
        final h = Map<String, dynamic>.from(raw as Map);
        final key = hiveKey('${h['sourceId']}::${h['showId']}');
        final cur = box.get(key);
        final curTs = cur == null
            ? -1
            : (cur['updatedAt'] as num? ?? -1).toInt();
        final newTs = (h['updatedAt'] as num? ?? 0).toInt();
        if (newTs > curTs) await box.put(key, h); // keep-newer, never delete
      }
    }
    await _mergeProfileRows(_myListBox, data['profileMyList']);
    await _mergeProfileRows(
      _historyBox,
      data['profileHistory'],
      keepNewer: true,
    );
    await _mergeKeyed(_readHistoryBox, data['readHistory'], asMap: true);
    await _mergeKeyed(_readPositionsBox, data['readPositions'], asMap: true);
    await _mergeKeyed(_listStatusBox, data['listStatus'], asMap: false);
    await _mergeKeyed(_resumeBox, data['resumePositions'], asMap: true);
    await _mergeKeyed(
      _trackerBindingsBox,
      data['trackerBindings'],
      asMap: false,
    );
    await _mergeKeyed(
      _readerOverridesBox,
      data['readerOverrides'],
      asMap: false,
    );
    await _mergeStats(data['statsActivity']);
  }

  /// Daily tallies: when both sides have the same day, the fuller one wins. A
  /// new phone may already have a thin row for it, and adding the two together
  /// would count the same episodes twice.
  Future<void> _mergeStats(Object? raw) async {
    if (!Hive.isBoxOpen(_statsBox) || raw is! Map) return;
    final box = Hive.box(_statsBox);
    num finished(Object? row) =>
        row is Map ? (row['e'] as num? ?? 0) + (row['c'] as num? ?? 0) : -1;
    for (final e in raw.entries) {
      final key = hiveKey(e.key.toString());
      if (box.containsKey(key) && finished(e.value) <= finished(box.get(key))) {
        continue;
      }
      await box.put(key, e.value);
    }
  }

  Future<void> _mergeProfileRows(
    String boxName,
    Object? raw, {
    bool keepNewer = false,
  }) async {
    if (!Hive.isBoxOpen(boxName) || raw is! Map) return;
    final box = Hive.box<Map>(boxName);
    for (final entry in raw.entries) {
      final key = hiveKey(entry.key.toString());
      final value = entry.value;
      if (value is! Map) continue;
      final row = Map<String, dynamic>.from(value);
      final current = box.get(key);
      if (current != null) {
        if (!keepNewer) continue;
        final currentMs = (current['updatedAt'] as num? ?? -1).toInt();
        final incomingMs = (row['updatedAt'] as num? ?? 0).toInt();
        if (incomingMs <= currentMs) continue;
      }
      await box.put(key, row);
    }
  }

  /// Union-merges a `{hiveKey: value}` map (as dumped by [_dumpKeyed]) into
  /// [box]: adds only keys not already present, never overwrites the current
  /// session's data. No-op when the box is closed or [raw] is missing/not a
  /// Map — covers both an old backup that lacks the key and a malformed one.
  Future<void> _mergeKeyed(
    String box,
    Object? raw, {
    required bool asMap,
  }) async {
    if (!Hive.isBoxOpen(box) || raw is! Map) return;
    if (asMap) {
      final b = Hive.box<Map>(box);
      for (final e in raw.entries) {
        final key = hiveKey(e.key.toString());
        if (b.containsKey(key)) continue;
        final v = e.value;
        if (v is Map) await b.put(key, Map<String, dynamic>.from(v));
      }
      return;
    }
    final b = Hive.box(box);
    for (final e in raw.entries) {
      final key = hiveKey(e.key.toString());
      if (!b.containsKey(key)) await b.put(key, e.value);
    }
  }
}
