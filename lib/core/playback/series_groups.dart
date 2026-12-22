import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestClient;
import 'package:watch_app/core/hive/safe_box.dart';

import '../supabase/cloud_postgrest.dart';
import '../supabase/supabase_service.dart';

/// How a series group picks its grid cover.
enum SeriesCoverMode { auto, entry, custom }

SeriesCoverMode _coverModeFromString(Object? raw) {
  switch (raw) {
    case 'entry':
      return SeriesCoverMode.entry;
    case 'custom':
      return SeriesCoverMode.custom;
    default:
      return SeriesCoverMode.auto;
  }
}

/// A user-made group of My List titles ("Fate" seasons 1-5 as one card).
/// Membership is exclusive: a title key lives in at most one group — see
/// [SeriesGroupStore.addMember].
class SeriesGroup {
  const SeriesGroup({
    required this.id,
    required this.title,
    required this.position,
    this.memberKeys = const [],
    this.coverMode = SeriesCoverMode.auto,
    this.coverMemberKey,
  });

  final String id;
  final String title;
  final int position;

  /// Title keys (`sourceId::id`) in hand-set order.
  final List<String> memberKeys;

  final SeriesCoverMode coverMode;

  /// Set only when [coverMode] is [SeriesCoverMode.entry].
  final String? coverMemberKey;

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'position': position,
    'member_keys': memberKeys,
    'cover_mode': coverMode.name,
    'cover_member_key': coverMemberKey,
  };

  static SeriesGroup? fromMap(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || title is! String || id.isEmpty || title.isEmpty) {
      return null;
    }
    final members = raw['member_keys'];
    return SeriesGroup(
      id: id,
      title: title,
      position: (raw['position'] as num?)?.toInt() ?? 0,
      memberKeys: members is List
          ? members.whereType<String>().toList()
          : const [],
      coverMode: _coverModeFromString(raw['cover_mode']),
      coverMemberKey: raw['cover_member_key'] as String?,
    );
  }
}

/// Random v4 UUID. Hand-rolled to avoid pulling in a package for one string
/// (same technique as other local-id generators in this codebase).
String _uuidV4() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int i, int j) =>
      b.sublist(i, j).map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}

/// Reads and writes the cloud table that backs series groups. Thin on
/// purpose — the store owns the logic, this owns the wire.
class SeriesGroupRemote {
  /// Not `series_groups`: versions up to 2.3.9-beta.2 ask for that name and
  /// replace the phone's groups with whatever comes back, so an empty table
  /// under it would delete them all. The server must keep answering 404 there.
  static const String _table = 'mylist_series_groups';

  SeriesGroupRemote(
    SupabaseService service, {
    PostgrestClient? vpsClient,
    String? Function()? accessToken,
  }) : _cloud = CloudPostgrest(
         service,
         vpsClient: vpsClient,
         accessToken: accessToken,
       );

  final CloudPostgrest _cloud;

  Future<List<Map<String, dynamic>>> groupsFor(String uid) async {
    final res = await _cloud.from(_table).select().eq('user_key', uid);
    return (res as List).cast<Map<String, dynamic>>();
  }

  Future<void> upsertGroup(Map<String, dynamic> row) =>
      _cloud.from(_table).upsert(row);

  Future<void> deleteGroup(String uid, String id) =>
      _cloud.from(_table).delete().match({'user_key': uid, 'id': id});
}

/// The user's series groups for My List. The local box is the read source and
/// every write bumps [revision]. Changes are saved here first, then sent to the
/// account and retried until they get there.
class SeriesGroupStore {
  SeriesGroupStore({
    SeriesGroupRemote? remote,
    String? Function()? currentUserId,
  }) : _remote = remote,
       _currentUserId = currentUserId;

  final SeriesGroupRemote? _remote;
  final String? Function()? _currentUserId;

  String? get _uid => _currentUserId?.call();

  /// Records that the group [id] changed here (edited or deleted) and sends it.
  /// The mark stays until the account has the change, so one made offline is
  /// neither lost nor undone by the next pull.
  Future<void> _changed(String id) async {
    await _box.put(_pendingKey, {
      ..._pending,
      id: DateTime.now().microsecondsSinceEpoch,
    });
    unawaited(_flush());
  }

  /// Changes the account doesn't have yet: group id to when it was made.
  Map<String, int> get _pending {
    final raw = _box.get(_pendingKey);
    return raw is Map ? raw.cast<String, int>() : const {};
  }

  /// Bumped on every local change, so a pull can tell its answer is outdated.
  int _edits = 0;
  Future<void>? _flushing;

  /// Sends pending changes one at a time, so quick edits can't arrive out of
  /// order. A group that no longer exists here is deleted from the account.
  Future<void> _flush() async {
    final r = _remote, uid = _uid;
    if (r == null || uid == null) return;
    await (_flushing ??= _runFlush(r, uid));
  }

  Future<void> _runFlush(SeriesGroupRemote r, String uid) async {
    try {
      await _adopt(uid);
      final tried = <String>{};
      while (_uid == uid) {
        final next = _pending.entries.where((e) => !tried.contains(e.key));
        if (next.isEmpty) return;
        final MapEntry(key: id, value: stamp) = next.first;
        final group = _byId(all(), id);
        try {
          await (group == null
              ? r.deleteGroup(uid, id)
              : r.upsertGroup(_rowFor(uid, group)));
        } catch (e) {
          debugPrint('[series_groups] cloud push failed: $e');
          tried.add(id);
          continue;
        }
        // Changed again while it was being sent: send the newer one too.
        final now = _pending;
        if (now[id] == stamp) {
          await _box.put(_pendingKey, {...now}..remove(id));
        }
      }
    } finally {
      _flushing = null;
    }
  }

  /// Ties the groups on this phone to the signed-in account. Groups made before
  /// that are uploaded; another account's are dropped, never uploaded into
  /// this one.
  Future<void> _adopt(String uid) async {
    final owner = _box.get(_ownerKey);
    if (owner == uid) return;
    if (owner == null) {
      final now = DateTime.now().microsecondsSinceEpoch;
      await _box.put(_pendingKey, {
        for (final g in all()) g.id: now,
        ..._pending,
      });
    } else {
      await _clear();
    }
    await _box.put(_ownerKey, uid);
  }

  /// Signing out: the groups leave with the account, like My List does. Kept
  /// when the account doesn't have them all yet, as this is the only copy.
  Future<void> forgetUser() async {
    if (_box.get(_ownerKey) == null || _pending.isNotEmpty) return;
    await _clear();
  }

  Future<void> _clear() async {
    _edits++;
    await _box.clear();
    if (Hive.isBoxOpen(syncMetaBox)) {
      await Hive.box(syncMetaBox).delete(_lastPullKey);
    }
    revision.value++;
  }

  static Map<String, dynamic> _rowFor(String uid, SeriesGroup g) => {
    'id': g.id,
    'user_key': uid,
    'title': g.title,
    'position': g.position,
    'member_keys': g.memberKeys,
    'cover_mode': g.coverMode.name,
    'cover_member_key': g.coverMemberKey,
  };

  static const String boxName = 'my_list_series_groups';
  static const String _groupsKey = '__series_groups__';
  static const String _pendingKey = '__pending__';
  static const String _ownerKey = '__owner__';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box get _box => Hive.box(boxName);

  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  List<SeriesGroup> all() {
    final raw = _box.get(_groupsKey);
    if (raw is! List) return const [];
    final out = raw.map(SeriesGroup.fromMap).whereType<SeriesGroup>().toList()
      ..sort((a, b) {
        final p = a.position.compareTo(b.position);
        return p != 0
            ? p
            : a.title.toLowerCase().compareTo(b.title.toLowerCase());
      });
    return out;
  }

  Future<void> _writeAll(List<SeriesGroup> groups) async {
    _edits++;
    await _box.put(_groupsKey, [for (final g in groups) g.toMap()]);
    revision.value++;
  }

  SeriesGroup? _byId(List<SeriesGroup> groups, String id) {
    for (final g in groups) {
      if (g.id == id) return g;
    }
    return null;
  }

  /// The group containing [key], or null when it's not grouped.
  SeriesGroup? groupOf(String key) {
    for (final g in all()) {
      if (g.memberKeys.contains(key)) return g;
    }
    return null;
  }

  Future<SeriesGroup?> create(String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return null;
    final groups = all();
    final group = SeriesGroup(
      id: _uuidV4(),
      title: trimmed,
      position: groups.isEmpty ? 0 : groups.last.position + 1,
    );
    await _writeAll([...groups, group]);
    await _changed(group.id);
    return group;
  }

  Future<bool> rename(String id, String title) async {
    final trimmed = title.trim();
    if (trimmed.isEmpty) return false;
    final groups = all();
    final existing = _byId(groups, id);
    if (existing == null) return false;
    final renamed = SeriesGroup(
      id: existing.id,
      title: trimmed,
      position: existing.position,
      memberKeys: existing.memberKeys,
      coverMode: existing.coverMode,
      coverMemberKey: existing.coverMemberKey,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == id) renamed else g,
    ]);
    await _changed(renamed.id);
    return true;
  }

  /// Removes the group. Titles are untouched — deleting a group loses the
  /// grouping, never anything from My List.
  Future<void> delete(String id) async {
    final groups = all();
    if (_byId(groups, id) == null) return;
    await _writeAll(groups.where((g) => g.id != id).toList());
    await _changed(id);
  }

  /// Adds [key] to [groupId], first removing it from whichever other group
  /// holds it (membership is exclusive). Dup-into-same-group is a no-op.
  Future<void> addMember(String groupId, String key) async {
    var groups = all();
    final target = _byId(groups, groupId);
    if (target == null) return;
    if (target.memberKeys.contains(key)) return;

    final stripped = <SeriesGroup>[];
    groups = [
      for (final g in groups)
        if (g.id != groupId && g.memberKeys.contains(key))
          _withoutMember(g, key, into: stripped)
        else
          g,
    ];

    final updatedTarget = _byId(groups, groupId)!;
    final withMember = SeriesGroup(
      id: updatedTarget.id,
      title: updatedTarget.title,
      position: updatedTarget.position,
      memberKeys: [...updatedTarget.memberKeys, key],
      coverMode: updatedTarget.coverMode,
      coverMemberKey: updatedTarget.coverMemberKey,
    );
    final result = [
      for (final g in groups)
        if (g.id == groupId) withMember else g,
    ];
    await _writeAll(result);
    await _changed(withMember.id);
    for (final g in stripped) {
      await _changed(g.id);
    }
  }

  SeriesGroup _withoutMember(
    SeriesGroup g,
    String key, {
    required List<SeriesGroup> into,
  }) {
    final updated = SeriesGroup(
      id: g.id,
      title: g.title,
      position: g.position,
      memberKeys: g.memberKeys.where((m) => m != key).toList(),
      coverMode: g.coverMode,
      coverMemberKey: g.coverMemberKey == key ? null : g.coverMemberKey,
    );
    into.add(updated);
    return updated;
  }

  Future<void> removeMember(String groupId, String key) async {
    final groups = all();
    final group = _byId(groups, groupId);
    if (group == null || !group.memberKeys.contains(key)) return;
    final updated = SeriesGroup(
      id: group.id,
      title: group.title,
      position: group.position,
      memberKeys: group.memberKeys.where((m) => m != key).toList(),
      coverMode: group.coverMode,
      coverMemberKey: group.coverMemberKey == key ? null : group.coverMemberKey,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == groupId) updated else g,
    ]);
    await _changed(updated.id);
  }

  Future<void> moveMember(String groupId, String key, int toIndex) async {
    final groups = all();
    final group = _byId(groups, groupId);
    if (group == null || !group.memberKeys.contains(key)) return;
    final members = group.memberKeys.where((m) => m != key).toList();
    members.insert(toIndex.clamp(0, members.length), key);
    final updated = SeriesGroup(
      id: group.id,
      title: group.title,
      position: group.position,
      memberKeys: members,
      coverMode: group.coverMode,
      coverMemberKey: group.coverMemberKey,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == groupId) updated else g,
    ]);
    await _changed(updated.id);
  }

  Future<void> setCoverAuto(String groupId) async {
    final groups = all();
    final group = _byId(groups, groupId);
    if (group == null) return;
    final updated = SeriesGroup(
      id: group.id,
      title: group.title,
      position: group.position,
      memberKeys: group.memberKeys,
      coverMode: SeriesCoverMode.auto,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == groupId) updated else g,
    ]);
    await _changed(updated.id);
  }

  Future<void> setCoverEntry(String groupId, String key) async {
    final groups = all();
    final group = _byId(groups, groupId);
    if (group == null || !group.memberKeys.contains(key)) return;
    final updated = SeriesGroup(
      id: group.id,
      title: group.title,
      position: group.position,
      memberKeys: group.memberKeys,
      coverMode: SeriesCoverMode.entry,
      coverMemberKey: key,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == groupId) updated else g,
    ]);
    await _changed(updated.id);
  }

  /// Drops [key] from whichever group holds it. A group left at 0 members is
  /// deleted outright; one left at 1+ members stays as-is (the user grouped
  /// it on purpose).
  Future<void> purgeTitle(String key) async {
    final groups = all();
    final holder = groups.where((g) => g.memberKeys.contains(key));
    if (holder.isEmpty) return;
    final group = holder.first;
    final remaining = group.memberKeys.where((m) => m != key).toList();
    if (remaining.isEmpty) {
      await delete(group.id);
      return;
    }
    final updated = SeriesGroup(
      id: group.id,
      title: group.title,
      position: group.position,
      memberKeys: remaining,
      coverMode: group.coverMode,
      coverMemberKey: group.coverMemberKey == key ? null : group.coverMemberKey,
    );
    await _writeAll([
      for (final g in groups)
        if (g.id == group.id) updated else g,
    ]);
    await _changed(updated.id);
  }

  // ── cloud ───────────────────────────────────────────────────────────────

  static const String syncMetaBox = 'library_sync_meta';
  static const String _lastPullKey = 'series_groups_last_pull';

  /// Sends what the account is missing, then takes its copy. Changes that
  /// could not be sent keep their local version.
  Future<void> pullFromCloud() async {
    final r = _remote, uid = _uid;
    if (r == null || uid == null) return;
    await _flush();
    final edits = _edits;
    final List<Map<String, dynamic>> rows;
    try {
      rows = await r.groupsFor(uid);
    } catch (e) {
      debugPrint('[series_groups] cloud pull failed: $e');
      return;
    }
    // Something changed while waiting, so this answer is already old. The next
    // sync asks again.
    if (_uid != uid || _box.get(_ownerKey) != uid || _edits != edits) return;
    final pending = _pending;
    final local = all();
    await _writeAll([
      for (final row in rows)
        if (SeriesGroup.fromMap(row) case final g?
            when !pending.containsKey(g.id))
          g,
      for (final g in local)
        if (pending.containsKey(g.id)) g,
    ]);
    if (Hive.isBoxOpen(syncMetaBox)) {
      await Hive.box(
        syncMetaBox,
      ).put(_lastPullKey, DateTime.now().millisecondsSinceEpoch);
    }
  }

  Future<void> pullFromCloudIfStale({
    Duration maxAge = const Duration(hours: 12),
  }) async {
    if (_remote == null || _uid == null) return;
    if (Hive.isBoxOpen(syncMetaBox)) {
      final last = Hive.box(syncMetaBox).get(_lastPullKey) as int?;
      if (last != null) {
        final age = DateTime.now().millisecondsSinceEpoch - last;
        if (age >= 0 && age < maxAge.inMilliseconds) {
          return _flush(); // still fresh; only retry what didn't get through
        }
      }
    }
    await pullFromCloud();
  }
}
