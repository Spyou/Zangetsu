import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/hive_key.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/hive/safe_box.dart';

/// A developer announcement fetched from the app's public announcements.json.
///
/// Read-only content: everything is rendered as plain text, and [actionUrl]
/// (if any) is opened in the system browser — only http/https are honoured.
/// No code is ever executed from an announcement.
class Announcement {
  const Announcement({
    required this.id,
    required this.title,
    required this.body,
    this.type = 'info',
    this.actionLabel,
    this.actionUrl,
    this.date,
    this.imageUrl,
    this.sourceId,
    this.showUrl,
    this.mode,
    this.imageHeaders,
  });

  /// Unique, stable id. Drives "show once" — never reuse an id for new content.
  final String id;
  final String title;
  final String body;

  /// 'info' | 'warning' | 'update' — drives the sheet's icon/accent only.
  final String type;

  /// Optional call-to-action. [actionUrl] opens in the browser (http/https).
  final String? actionLabel;
  final String? actionUrl;

  /// Publish date string from the JSON (display only).
  final String? date;

  /// Optional image — shown full-width in the sheet and as the list thumbnail.
  final String? imageUrl;

  /// Only for a new-episode alert (`type == 'episode'`): which show it is for,
  /// so tapping it opens that show. [mode] is the show's content mode name
  /// (`anime` / `manga` / `novel`) and [imageHeaders] the cover's request
  /// headers. Null on every announcement and push.
  final String? sourceId;
  final String? showUrl;
  final String? mode;
  final Map<String, String>? imageHeaders;

  bool get isEpisodeAlert =>
      type == 'episode' &&
      (sourceId ?? '').isNotEmpty &&
      (showUrl ?? '').isNotEmpty;

  /// Parse one entry from the fetched JSON. Returns null when it's missing the
  /// required id/title, or when the action is malformed (so bad data is skipped
  /// rather than crashing the fetch).
  static Announcement? fromJson(Map<dynamic, dynamic> m) {
    final id = (m['id'] ?? '').toString().trim();
    final title = (m['title'] ?? '').toString().trim();
    if (id.isEmpty || title.isEmpty) return null;

    String? label;
    String? url;
    final action = m['action'];
    if (action is Map) {
      final l = (action['label'] ?? '').toString().trim();
      final u = (action['url'] ?? '').toString().trim();
      // Only honour real web links; anything else is dropped (no code exec).
      if (l.isNotEmpty &&
          (u.startsWith('http://') || u.startsWith('https://'))) {
        label = l;
        url = u;
      }
    }

    final img = (m['imageUrl'] ?? m['image'] ?? '').toString().trim();
    return Announcement(
      id: id,
      title: title,
      body: (m['body'] ?? '').toString().trim(),
      type: (m['type'] ?? 'info').toString().trim().toLowerCase(),
      actionLabel: label,
      actionUrl: url,
      date: (m['date'] as String?)?.trim(),
      imageUrl: img.isEmpty ? null : img,
    );
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'body': body,
    'type': type,
    'actionLabel': actionLabel,
    'actionUrl': actionUrl,
    'date': date,
    'imageUrl': imageUrl,
    if (sourceId != null) 'sourceId': sourceId,
    if (showUrl != null) 'showUrl': showUrl,
    if (mode != null) 'mode': mode,
    if (imageHeaders != null) 'imageHeaders': imageHeaders,
  };

  static Announcement fromMap(Map m) => Announcement(
    id: (m['id'] ?? '').toString(),
    title: (m['title'] ?? '').toString(),
    body: (m['body'] ?? '').toString(),
    type: (m['type'] ?? 'info').toString(),
    actionLabel: m['actionLabel'] as String?,
    actionUrl: m['actionUrl'] as String?,
    date: m['date'] as String?,
    imageUrl: m['imageUrl'] as String?,
    sourceId: m['sourceId'] as String?,
    showUrl: m['showUrl'] as String?,
    mode: m['mode'] as String?,
    imageHeaders: m['imageHeaders'] is Map
        ? (m['imageHeaders'] as Map).map((k, v) => MapEntry('$k', '$v'))
        : null,
  );
}

/// Local, device-only store of received announcements (Hive). Keeps the history
/// shown in the Notifications screen and a per-id "seen" flag so the launch
/// sheet pops only once per announcement.
class AnnouncementStore {
  static const String boxName = 'announcements';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box get _box => Hive.box(boxName);

  /// Deleted ids are kept as `[id, timestamp]` under `deleted:<id>`. A List, not
  /// a Map, so the list, the unseen count and every `whereType<Map>` here ignore
  /// it. The id is kept inside because the key may be a hash (see [_key]) and a
  /// backup has to say WHICH ids were deleted.
  String _tombstone(String id) => hiveKey('deleted:$id');

  /// The box key for an announcement id. An id from a feed or a push can be
  /// any length, and a key over 255 bytes corrupts the whole box on a release
  /// build (see [hiveKey]). Short ids, which is all of them so far, are
  /// unchanged.
  String _key(String id) => hiveKey(id);

  /// Whether this id was deleted by the user. A deleted notification must never
  /// come back: the feed is re-fetched every launch and a push can be recorded
  /// twice, and both go through [saveNew] / [has].
  bool isDeleted(String id) => _box.containsKey(_tombstone(id));

  /// True when the id is stored OR was deleted — "already dealt with", which is
  /// what the feed and push code mean when they ask.
  bool has(String id) => _box.containsKey(_key(id)) || isDeleted(id);

  /// Store a newly-received announcement as unseen. No-op if already stored or
  /// deleted, so re-fetching the same feed never resurrects a dismissed one.
  /// [receivedAt] is a monotonic stamp used only for ordering the history list.
  Future<void> saveNew(Announcement a, int receivedAt) async {
    if (has(a.id)) return;
    await _box.put(_key(a.id), {
      ...a.toMap(),
      'seen': false,
      'receivedAt': receivedAt,
    });
  }

  Future<void> _bury(String id) =>
      _box.put(_tombstone(id), [id, DateTime.now().millisecondsSinceEpoch]);

  /// Deletes one notification for good (it stays deleted — see [isDeleted]).
  /// Returns what was stored so the caller can offer Undo via [putBack].
  Future<Map?> remove(String id) async {
    final raw = _box.get(_key(id));
    await _box.delete(_key(id));
    await _bury(id);
    return raw is Map ? Map<String, dynamic>.from(raw) : null;
  }

  /// Deletes every notification. Returns them for Undo.
  Future<List<Map>> clearAll() async {
    final removed = <Map>[];
    for (final k in _box.keys.toList()) {
      final raw = _box.get(k);
      if (raw is! Map) continue;
      final id = (raw['id'] ?? k).toString();
      removed.add(Map<String, dynamic>.from(raw));
      await _box.delete(k);
      await _bury(id);
    }
    return removed;
  }

  /// Undo: puts [raw] (what [remove] / [clearAll] returned) back and forgets the
  /// deletion.
  Future<void> putBack(Map raw) async {
    final id = (raw['id'] ?? '').toString();
    if (id.isEmpty) return;
    await _box.delete(_tombstone(id));
    await _box.put(_key(id), Map<String, dynamic>.from(raw));
  }

  Future<void> markSeen(String id) async {
    final raw = _box.get(_key(id));
    if (raw is Map && raw['seen'] != true) {
      await _box.put(_key(id), {...raw, 'seen': true});
    }
  }

  Future<void> markAllSeen() async {
    for (final k in _box.keys.toList()) {
      final raw = _box.get(k);
      if (raw is Map && raw['seen'] != true) {
        await _box.put(k, {...raw, 'seen': true});
      }
    }
  }

  /// Received announcements, newest first (by [receivedAt]).
  List<Announcement> all() {
    final rows = _box.values.whereType<Map>().toList()
      ..sort(
        (a, b) => ((b['receivedAt'] as num?) ?? 0).compareTo(
          (a['receivedAt'] as num?) ?? 0,
        ),
      );
    return rows.map(Announcement.fromMap).toList();
  }

  /// Whether a given stored announcement id is still unseen.
  bool isUnseen(String id) {
    final raw = _box.get(_key(id));
    return raw is Map && raw['seen'] != true;
  }

  int unseenCount() =>
      _box.values.whereType<Map>().where((m) => m['seen'] != true).length;

  // ── for backup ─────────────────────────────────────────────────────────────

  /// Every stored notification as saved (including `seen` and `receivedAt`), in
  /// no particular order.
  List<Map<String, dynamic>> rows() => [
    for (final raw in _box.values.whereType<Map>())
      Map<String, dynamic>.from(raw),
  ];

  /// The ids the user deleted.
  List<String> deletedIds() => [
    for (final raw in _box.values)
      if (raw is List && raw.isNotEmpty && raw.first is String)
        raw.first as String,
  ];

  /// A row from a backup or the cloud, reduced to the fields we know and the
  /// right types, so a hand-edited or newer file can't put junk into the list.
  static Map<String, dynamic> cleanRow(Map raw) {
    String? str(String k) {
      final v = raw[k];
      return v is String && v.isNotEmpty ? v : null;
    }

    // Only real web links ever open from a notification.
    String? web(String? u) =>
        u != null && (u.startsWith('http://') || u.startsWith('https://'))
        ? u
        : null;

    final headers = raw['imageHeaders'];
    return {
      'id': (raw['id'] ?? '').toString(),
      'title': (raw['title'] ?? '').toString(),
      'body': (raw['body'] ?? '').toString(),
      'type': (raw['type'] ?? 'info').toString(),
      'actionLabel': str('actionLabel'),
      'actionUrl': web(str('actionUrl')),
      'date': str('date'),
      'imageUrl': str('imageUrl'),
      if (str('sourceId') != null) 'sourceId': str('sourceId'),
      if (str('showUrl') != null) 'showUrl': str('showUrl'),
      if (ContentMode.values.any((m) => m.name == raw['mode']))
        'mode': raw['mode'],
      if (headers is Map)
        'imageHeaders': headers.map((k, v) => MapEntry('$k', '$v')),
      'seen': raw['seen'] == true,
      'receivedAt': raw['receivedAt'] is num
          ? (raw['receivedAt'] as num).toInt()
          : 0,
    };
  }

  /// Adds [row] (a map from [rows], a backup or the cloud) unless that id is
  /// stored or was deleted. Keeps `seen` and `receivedAt` as they were. Returns
  /// whether it was added.
  Future<bool> restoreRow(Map row) async {
    final clean = cleanRow(row);
    final id = clean['id'] as String;
    if (id.isEmpty || (clean['title'] as String).isEmpty || has(id)) {
      return false;
    }
    await _box.put(_key(id), clean);
    return true;
  }

  /// Applies a deletion made elsewhere: removes the notification if it is here,
  /// and remembers the id so it can't come back.
  Future<void> applyDeleted(String id) async {
    if (id.isEmpty || isDeleted(id)) return;
    await _box.delete(_key(id));
    await _bury(id);
  }

  /// Every deletion with the time it was made, for syncing.
  List<({String id, int at})> deletions() => [
    for (final raw in _box.values)
      if (raw is List && raw.length >= 2 && raw.first is String)
        (id: raw.first as String, at: (raw[1] as num?)?.toInt() ?? 0),
  ];

  /// Applies a deletion made elsewhere at [at] (keeps that time, so the two
  /// sides agree on when it happened).
  Future<void> applyDeletedAt(String id, int at) async {
    if (id.isEmpty) return;
    await _box.delete(_key(id));
    await _box.put(_tombstone(id), [id, at]);
  }

  /// Wipes everything: notifications and the record of deleted ones. Used when
  /// the signed-in account changes, so one account's list never reaches another.
  Future<void> clearLocal() => _box.clear();
}
