import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'apple_companion.dart';

/// Lets the phone remote see and change what the TV Search page searches
/// on: a metadata provider, Stremio, or a source.
///
/// The TV Search page attaches while it is the page on screen; its snapshot
/// rides along in the remote's `state` reply as `searchSource`, and the
/// phone's `searchSource` command switches it.
class TvSearchSourceBridge {
  TvSearchSourceBridge._();

  /// The single bridge the TV Search page and the companion router share.
  static final TvSearchSourceBridge instance = TvSearchSourceBridge._();

  Object? _owner;
  Map<String, dynamic>? Function()? _snapshot;
  void Function(String id)? _onSwitch;
  void Function(String key, String id)? _onFilter;
  void Function(Set<String> ids)? _onSources;
  StreamSubscription<Object?>? _sub;
  String? _lastPush;
  bool _pushedOnce = false;

  /// Shares [owner]'s search with the remote.
  ///
  /// [snapshot] returns `{id, name, sources: [{id, name}]}` for the current
  /// target and the ones it can switch to; [onSwitch] switches to a target
  /// id from that list (throwing a [StateError] for an unknown one); each
  /// event on [changes] re-sends the snapshot. [onFilter] flips one
  /// Filters & Genres choice (a group `key` and choice `id` from the
  /// snapshot's `filters`, or key `clear` to reset them all); leave it null
  /// when the page offers no filters.
  void attach(
    Object owner, {
    required Map<String, dynamic>? Function() snapshot,
    required void Function(String id) onSwitch,
    void Function(String key, String id)? onFilter,
    void Function(Set<String> ids)? onSources,
    required Stream<Object?> changes,
  }) {
    final same = identical(_owner, owner);
    _owner = owner;
    _snapshot = snapshot;
    _onSwitch = onSwitch;
    _onFilter = onFilter;
    _onSources = onSources;
    if (!same) {
      unawaited(_sub?.cancel());
      _sub = changes.listen((_) => _push());
    }
    _push();
  }

  /// Stops sharing [owner]'s search; ignored when another owner holds it.
  void detach(Object owner) {
    if (!identical(_owner, owner)) return;
    unawaited(_sub?.cancel());
    _sub = null;
    _owner = null;
    _snapshot = null;
    _onSwitch = null;
    _onFilter = null;
    _onSources = null;
    _push();
  }

  /// The attached search's snapshot, or null when no TV Search page is on
  /// screen.
  Map<String, dynamic>? snapshot() {
    try {
      return _snapshot?.call();
    } catch (_) {
      return null;
    }
  }

  /// Handles the phone's `searchSource` command (`sourceId`, a target id):
  /// switches the TV Search page to it and returns `{ok, searchSource}`.
  ///
  /// Throws a [StateError] the phone shows when no TV Search page is on
  /// screen or the target is not one it offers.
  Map<String, dynamic> handle(Map<String, dynamic> request) {
    final onSwitch = _onSwitch;
    final before = snapshot();
    if (onSwitch == null || before == null) {
      throw StateError('Open Search on the TV first.');
    }
    final id = request['sourceId'];
    final offered = before['sources'];
    if (id is! String ||
        offered is! List ||
        !offered.any((s) => s is Map && s['id'] == id)) {
      throw StateError('That source is not available on the TV.');
    }
    onSwitch(id);
    final name = offered.firstWhere((s) => s is Map && s['id'] == id)['name'];
    return {
      'ok': true,
      'searchSource': {...before, 'id': id, 'name': name},
    };
  }

  /// Handles the phone's `searchFilters` command (`key` and `value`): flips
  /// that Filters & Genres choice on the TV Search page and returns
  /// `{ok, searchSource}` with the updated filters.
  ///
  /// Throws a [StateError] the phone shows when no TV Search page with
  /// filters is on screen or the request is malformed.
  Map<String, dynamic> handleFilter(Map<String, dynamic> request) {
    final onFilter = _onFilter;
    if (onFilter == null || snapshot() == null) {
      throw StateError('Open Search on the TV first.');
    }
    final key = request['key'];
    final value = request['value'];
    if (key is! String || (key != 'clear' && value is! String)) {
      throw StateError('That filter is not available on the TV.');
    }
    onFilter(key, value is String ? value : '');
    final after = snapshot();
    _push();
    return {'ok': true, 'searchSource': ?after};
  }

  /// Handles the phone's `searchSources` command (`ids`: the Sources sheet's
  /// cards turned on): runs the TV search on them the way the TV Sources
  /// page does and returns `{ok, searchSource}`.
  ///
  /// Throws a [StateError] the phone shows when no TV Search page is on
  /// screen, nothing is turned on, or an id is not one it offers.
  Map<String, dynamic> handleSources(Map<String, dynamic> request) {
    final onSources = _onSources;
    final before = snapshot();
    if (onSources == null || before == null) {
      throw StateError('Open Search on the TV first.');
    }
    final raw = request['ids'];
    final ids = raw is List
        ? {
            for (final id in raw)
              if (id is String) id,
          }
        : null;
    if (ids == null || ids.isEmpty) {
      throw StateError('Turn on at least one source.');
    }
    onSources(ids);
    return {'ok': true, 'searchSource': ?snapshot()};
  }

  /// Re-sends the snapshot to the native receiver, for example after the
  /// page rebuilt its search for a new target.
  void refresh() => _push();

  /// Android only: sends the snapshot (or null) to the native receiver when
  /// it changed, for its `state` reply. Apple reads [snapshot] directly.
  void _push() {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final snap = snapshot();
    final json = snap == null ? null : jsonEncode(snap);
    if (_pushedOnce && json == _lastPush) return;
    _pushedOnce = true;
    _lastPush = json;
    unawaited(
      const CompanionChannel()
          .invokeMethod<void>('receiverSearchSource', json)
          .catchError((_) {}),
    );
  }
}
