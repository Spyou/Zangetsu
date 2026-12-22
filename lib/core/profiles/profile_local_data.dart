import 'package:hive_flutter/hive_flutter.dart';

import 'profile_scope.dart';

/// The Hive boxes that keep a profile's own data on this phone, keyed by
/// profile id (`p:<id>::…`; the default profile uses the plain legacy keys).
/// My List, Watch history and Read history are listed too, though sign-out
/// already clears them.
const _profileDataBoxes = [
  'resume_positions',
  'list_status',
  'list_categories',
  'read_positions',
  'watch_history',
  'my_list',
  'read_history',
  'stats_activity',
];

/// Whether this phone still holds data that belongs to [profileId].
///
/// For the default profile that means any plain (non-`p:`) key. Those keys
/// carry no account, so data there may be the current account's own: the
/// answer is only "no" when the whole bucket is empty, which proves nothing is
/// left to protect. Errs towards true everywhere else: a box that isn't open,
/// or can't be read, can't be ruled out.
Future<bool> profileHasLocalData(String profileId) async {
  for (final name in _profileDataBoxes) {
    final keys = _keysOf(name);
    if (keys == null) return true;
    if (keys.any((key) => profileOwnsKey(key, profileId))) return true;
  }
  return false;
}

/// The keys of an open box, whatever type it was opened with: most of these
/// are `Box<Map>`, two are untyped, and `Hive.box<E>` throws on a mismatch.
/// Null when the box isn't open or can't be read.
Iterable<dynamic>? _keysOf(String name) {
  if (!Hive.isBoxOpen(name)) return null;
  try {
    return Hive.box<Map>(name).keys;
  } catch (_) {
    /* not a Box<Map> */
  }
  try {
    return Hive.box(name).keys;
  } catch (_) {
    return null;
  }
}
