import 'package:hive/hive.dart';

/// Codec that dumps and restores the plain preference Hive boxes.
///
/// Excluded intentionally:
///   - `discord`           — may hold the RPC auth token
///   - `provider_settings` — belongs to the Sources bundle
///   - `auth_cache`        — authentication token cache
///   - `*_cache`           — transient caches, not user preferences
///   - `genre_catalog`     — AniList's genre list, re-fetched on demand
///   - `download_prefs`    — holds the download LOCATION, which on a custom
///                           folder is a device-specific SAF `content://` URI.
///                           Restoring it onto another phone points downloads
///                           at a folder that does not exist and cannot be
///                           written. Add only with per-key handling.
///   - `pinned_sources`, `subscriptions` — reference source ids the restoring
///                           device may not have installed
///   - `zmode_matches`     — same reason: it is nothing but source ids
///                           (which source plays each metadata title)
///
/// Every box here must be OPENED DURING BOOTSTRAP. [_boxFor] returns null for a
/// closed box and [build] skips it silently, so a lazily-opened box would look
/// backed up and quietly save nothing.
class SettingsBackup {
  SettingsBackup({String? Function()? currentUserId})
    : _currentUserId = currentUserId;

  /// Who is signed in. When given, `viewer_profiles` is exported for that
  /// account (and the signed-out "local" one) only, so a backup never carries
  /// the profile names, bios or avatars of an account that used this phone
  /// earlier.
  final String? Function()? _currentUserId;

  static const _ownerKeyPrefixes = [
    'profiles:',
    'active:',
    'pending:',
    'recoverable:',
    'dismissed-recovery:',
  ];

  bool _isOtherAccountsKey(String key) {
    final ownerOf = _currentUserId;
    if (ownerOf == null) return false;
    final owner = ownerOf() ?? 'local';
    for (final prefix in _ownerKeyPrefixes) {
      if (!key.startsWith(prefix)) continue;
      final keyOwner = key.substring(prefix.length);
      return keyOwner != owner && keyOwner != 'local';
    }
    return false;
  }

  static const List<String> boxNames = [
    'playback_prefs', // player, subtitle style, DNS, speed, etc.
    'app_prefs', // active source + app-level prefs
    'search_prefs', // search source inclusion prefs
    'title_prefs', // per-title remembered quality
    // Added 2026-08-29 — these are plain user settings that were simply never
    // added as the features landed, so a restore silently lost them.
    'reader_prefs', // manga/novel reader defaults + tap zones
    'theme_prefs', // accent colour, Material You
    'nav_prefs', // which tabs the bottom bar shows, and their order
    'search_view_prefs', // search layout (grid vs rows)
    'ui_prefs', // list sort / reveal animation
    'tracker_switch_prefs', // last-selected list view
    'privacy_prefs', // incognito
    'novel_lang_prefs', // novel language filter
    'cloudstream_lang_prefs', // CloudStream language filter
    'torrent_prefs', // torrent settings
    'locale_prefs', // app language override
    'zmode_prefs', // Zangetsu Mode toggle + stream kind
    'source_domain_overrides', // per-source domain the user set by hand
    'zmode_source', // which source plays each kind in Zangetsu Mode
    'metadata_provider', // AniList vs MAL for anime metadata
    'app_font_prefs', // the UI font
    'home_rows_prefs', // per-layout home row order + visibility
    'streaming_prefs', // streaming-service region + pinned service rows
    'zmode_source_order', // Source Priority: which source Auto Resolve tries first
    'viewer_profiles', // per-account profile names and Kids-mode preference
    'remote_prefs', // phone remote: show button names or icons only
    'torbox_prefs', // TorBox filters and link names; the key is stored apart
  ];

  /// Returns a map of `{boxName: {key: value, ...}}` for every open box.
  /// Closed boxes are silently skipped.
  Map<String, dynamic> build() {
    final out = <String, dynamic>{};
    for (final name in boxNames) {
      final box = _boxFor(name);
      if (box == null) continue;
      out[name] = Map<String, dynamic>.from(
        (box.toMap() as Map).map((k, v) => MapEntry(k.toString(), v)),
      );
      if (name == 'viewer_profiles') {
        (out[name] as Map<String, dynamic>).removeWhere(
          (key, _) => _isOtherAccountsKey(key),
        );
      }
      // The key isn't in the backup, and TorBox switched on without one can
      // still hide torrent links.
      if (name == 'torbox_prefs') {
        (out[name] as Map<String, dynamic>).remove('enabled');
      }
    }
    return out;
  }

  /// Overwrites each box with the entries from [data].
  /// Closed boxes and unknown box names are silently skipped.
  /// Never calls `clear()` — only `putAll`.
  Future<void> merge(Map<String, dynamic> data) async {
    for (final entry in data.entries) {
      final kv = entry.value;
      if (kv is! Map) continue;
      final box = _boxFor(entry.key);
      if (box == null) continue;
      // Per-key put (not putAll): a Box<Map> rejects a Map<String,dynamic> whose
      // static value type isn't Map, whereas put() checks each value at runtime.
      for (final e in kv.entries) {
        await box.put(e.key, e.value);
      }
    }
  }

  /// The already-open box for [name] regardless of the type it was opened with:
  /// some prefs boxes are `Box<Map>` (e.g. `title_prefs`), some `Box<String>`
  /// (e.g. `source_domain_overrides`), others `Box<dynamic>`, and a mismatched
  /// `Hive.box<E>(name)` throws. Null when the box isn't open (or is an
  /// unexpected type) — a listed box that lands here saves NOTHING while still
  /// looking backed up, which is why every type in [boxNames] needs a case.
  dynamic _boxFor(String name) {
    if (!Hive.isBoxOpen(name)) return null;
    try {
      return Hive.box<Map>(name);
    } catch (_) {
      /* not a Box<Map> */
    }
    try {
      return Hive.box<String>(name);
    } catch (_) {
      /* not a Box<String> */
    }
    try {
      return Hive.box(name);
    } catch (_) {
      /* not a Box<dynamic> either */
    }
    return null;
  }
}
