import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/hive_key.dart';
import 'package:watch_app/core/hive/safe_box.dart';

import '../mode/content_mode.dart';

/// A subscribed show — we re-check its source for new episodes or chapters
/// (CloudStream-style). [lastCount] is the count seen at the last check; a
/// higher count on a later check means there's something new → notify.
class Subscription {
  const Subscription({
    required this.sourceId,
    required this.url,
    required this.title,
    this.cover,
    this.coverHeaders,
    this.lastCount = 0,
    this.mode = ContentMode.anime,
    this.updatedAt,
    this.sourceName,
  });

  final String sourceId;
  final String url;
  final String title;
  final String? cover;
  final Map<String, String>? coverHeaders;
  final int lastCount;

  /// What this show is, so an alert can say "chapter" rather than "episode"
  /// and tapping it opens the reader instead of the player. Defaults to anime
  /// for subscriptions saved before reading modes were covered.
  final ContentMode mode;

  /// When the user subscribed (ms since epoch), so that when this device and the
  /// account disagree about a show — one says unsubscribed, the other still
  /// subscribed — the later action wins. Null on subscriptions saved before this
  /// existed.
  final int? updatedAt;

  /// The source's display name when it was subscribed ("AnimePahe"), so a show
  /// restored onto a phone WITHOUT that source can say which one to install.
  /// Null when it wasn't known.
  final String? sourceName;

  /// Stable key for the box (one entry per source+show).
  String get key => '$sourceId|$url';

  Subscription copyWith({int? lastCount, int? updatedAt, String? sourceName}) =>
      Subscription(
        sourceId: sourceId,
        url: url,
        title: title,
        cover: cover,
        coverHeaders: coverHeaders,
        lastCount: lastCount ?? this.lastCount,
        mode: mode,
        updatedAt: updatedAt ?? this.updatedAt,
        sourceName: sourceName ?? this.sourceName,
      );

  bool get isReading => mode != ContentMode.anime;

  /// "chapter" / "episode", for the alert text.
  String get unit => isReading ? 'Chapter' : 'Episode';

  Map<String, dynamic> toMap() => {
    'sourceId': sourceId,
    'url': url,
    'title': title,
    'cover': cover,
    'coverHeaders': coverHeaders,
    'lastCount': lastCount,
    'mode': mode.name,
    if (updatedAt != null) 'updatedAt': updatedAt,
    if (sourceName != null) 'sourceName': sourceName,
  };

  static Subscription fromMap(Map m) => Subscription(
    sourceId: (m['sourceId'] ?? '').toString(),
    url: (m['url'] ?? '').toString(),
    title: (m['title'] ?? '').toString(),
    cover: m['cover'] as String?,
    coverHeaders: (m['coverHeaders'] is Map)
        ? (m['coverHeaders'] as Map).map((k, v) => MapEntry('$k', '$v'))
        : null,
    lastCount: (m['lastCount'] as num?)?.toInt() ?? 0,
    mode: ContentMode.values.firstWhere(
      (e) => e.name == m['mode'],
      orElse: () => ContentMode.anime,
    ),
    updatedAt: (m['updatedAt'] as num?)?.toInt(),
    sourceName:
        m['sourceName'] is String && (m['sourceName'] as String).isNotEmpty
        ? m['sourceName'] as String
        : null,
  );
}

/// Local, device-only store of subscribed shows (Hive). Opened once at startup
/// — also usable from a background isolate after [init].
class SubscriptionStore {
  static const String boxName = 'subscriptions';

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
  }

  Box get _box => Hive.box(boxName);

  List<Subscription> all() => _box.values
      .whereType<Map>()
      .map(Subscription.fromMap)
      .where((s) => s.url.isNotEmpty)
      .toList();

  /// The box key. A show url can carry a multi-kilobyte blob, and a key over 255
  /// bytes corrupts the whole box on a release build (see [hiveKey]). Ordinary
  /// keys are unchanged.
  static String _k(String sourceId, String url) => hiveKey('$sourceId|$url');

  bool contains(String sourceId, String url) =>
      _box.containsKey(_k(sourceId, url));

  /// A removal is kept as `[sourceId, url, ms]` under `deleted:<key>` (a List, so
  /// [all] ignores it). Without it a show unsubscribed on one device would be
  /// brought back by the account's older copy.
  static String _t(String sourceId, String url) =>
      hiveKey('deleted:$sourceId|$url');

  /// Subscribes (or re-subscribes): stamps the time and forgets any removal.
  Future<void> add(Subscription sub) async {
    await put(sub.copyWith(updatedAt: DateTime.now().millisecondsSinceEpoch));
    await _box.delete(_t(sub.sourceId, sub.url));
  }

  /// Stores [sub] exactly as given — for restoring from the account or a backup,
  /// where the original time must be kept.
  Future<void> put(Subscription sub) =>
      _box.put(_k(sub.sourceId, sub.url), sub.toMap());

  Future<void> remove(String sourceId, String url) async {
    await _box.delete(_k(sourceId, url));
    await _box.put(_t(sourceId, url), [
      sourceId,
      url,
      DateTime.now().millisecondsSinceEpoch,
    ]);
  }

  /// A removal made elsewhere at [at]: drops the show and remembers when.
  Future<void> applyRemovedAt(String sourceId, String url, int at) async {
    await _box.delete(_k(sourceId, url));
    await _box.put(_t(sourceId, url), [sourceId, url, at]);
  }

  /// Forgets a removal (the show was subscribed again, later, elsewhere).
  Future<void> clearRemoval(String sourceId, String url) =>
      _box.delete(_t(sourceId, url));

  /// When [sourceId]/[url] was removed here, or null.
  int? removedAt(String sourceId, String url) {
    final raw = _box.get(_t(sourceId, url));
    return raw is List && raw.length >= 3 ? (raw[2] as num?)?.toInt() : null;
  }

  /// Every removal, for syncing.
  List<({String sourceId, String url, int at})> removals() => [
    for (final raw in _box.values)
      if (raw is List &&
          raw.length >= 3 &&
          raw[0] is String &&
          raw[1] is String)
        (
          sourceId: raw[0] as String,
          url: raw[1] as String,
          at: (raw[2] as num?)?.toInt() ?? 0,
        ),
  ];

  /// Wipes subscriptions and removals. Used when the signed-in account changes,
  /// so one account's shows never reach another.
  Future<void> clearLocal() => _box.clear();

  /// Persist a fresh episode count after a check.
  Future<void> setCount(String sourceId, String url, int count) async {
    final raw = _box.get(_k(sourceId, url));
    if (raw is Map) {
      await _box.put(
        _k(sourceId, url),
        Subscription.fromMap(raw).copyWith(lastCount: count).toMap(),
      );
    }
  }
}
