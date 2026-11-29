import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';

import '../hive/safe_box.dart';

/// Where a custom poster may be applied. Each maps to a real Zangetsu
/// surface, so a user can keep RPDB-style art on Home without replacing the
/// covers in Search or My List.
enum CustomPosterSurface {
  home('home'),
  continueWatching('continue_watching'),
  collections('collections'),
  library('library'),
  search('search'),
  details('details');

  const CustomPosterSurface(this.key);

  final String key;

  static CustomPosterSurface? fromKey(String key) {
    for (final surface in values) {
      if (surface.key == key) return surface;
    }
    return null;
  }
}

/// Persisted Custom Poster Source settings.
///
/// One trimmed URL pattern, an on/off switch, and a per-surface allow-list that defaults
/// to every surface. Reads are synchronous because poster cards resolve during
/// build; Hive is only touched on init and on an actual change.
///
/// Like [StreamingPrefs] and [AnimationPrefs], the class is static and
/// box-guarded: with no Hive box open (widget tests, first frame) it keeps an
/// in-memory copy and simply skips persistence.
class CustomPosterPrefs {
  CustomPosterPrefs._();

  static const String boxName = 'custom_poster_source';
  static const String _patternKey = 'pattern';
  static const String _enabledKey = 'enabled';
  static const String _surfacesKey = 'enabledSurfaces';
  static const String _hideLabelsKey = 'hideLabelsOnCustom';

  /// Bumped on every write. Poster cards listen so changing or clearing the
  /// pattern updates art already on screen without a restart.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static String? _memoryPattern;
  static bool _memoryEnabled = true;
  static Set<CustomPosterSurface>? _memorySurfaces;
  static bool? _memoryHideLabels;

  static Box? get _box => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;

  // Poster cards read these during build, once per card per frame. The values
  // only change when [revision] does, so they are computed once per revision
  // instead of re-reading Hive and rebuilding the surface set every time.
  static int _cacheRevision = -1;
  static String _cachedPattern = '';
  static bool _cachedEnabled = true;
  static bool _cachedHideLabels = true;
  static Set<CustomPosterSurface> _cachedSurfaces = const {};

  static void _refreshCache() {
    if (_cacheRevision == revision.value) return;
    _cacheRevision = revision.value;
    _cachedPattern = _readPattern();
    _cachedEnabled = _readEnabled();
    _cachedHideLabels = _readHideLabels();
    _cachedSurfaces = _readSurfaces();
  }

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) await openBoxSafely(boxName);
    // The box just became readable: drop anything cached from before it.
    revision.value++;
  }

  /// The saved pattern, trimmed. Empty means "not configured".
  static String get pattern {
    _refreshCache();
    return _cachedPattern;
  }

  static String _readPattern() {
    final stored = _box?.get(_patternKey);
    final value = stored is String ? stored : _memoryPattern;
    return (value ?? '').trim();
  }

  /// Master switch. Defaults to on (a saved pattern is active).
  static bool get enabled {
    _refreshCache();
    return _cachedEnabled;
  }

  static bool _readEnabled() {
    final stored = _box?.get(_enabledKey);
    return stored is bool ? stored : _memoryEnabled;
  }

  /// Surfaces the pattern applies to. Defaults to all of them.
  static Set<CustomPosterSurface> get enabledSurfaces {
    _refreshCache();
    return {..._cachedSurfaces};
  }

  static Set<CustomPosterSurface> _readSurfaces() {
    final stored = _box?.get(_surfacesKey);
    final List<dynamic>? raw = stored is List
        ? stored
        : _memorySurfaces?.map((s) => s.key).toList();
    if (raw == null) return CustomPosterSurface.values.toSet();
    final result = <CustomPosterSurface>{};
    for (final key in raw) {
      final surface = CustomPosterSurface.fromKey('$key');
      if (surface != null) result.add(surface);
    }
    return result;
  }

  /// Hide Zangetsu's own badges/inside-title when a custom poster is shown.
  ///
  /// Services such as RPDB bake ratings and logos into their artwork, so the
  /// usual quality / score / sub-dub / progress tags would overlap it. On by
  /// default; turn it off in Settings to keep the labels over custom art.
  static bool get hideLabelsOnCustom {
    _refreshCache();
    return _cachedHideLabels;
  }

  static bool _readHideLabels() {
    final stored = _box?.get(_hideLabelsKey);
    return stored is bool ? stored : (_memoryHideLabels ?? true);
  }

  static Future<void> setHideLabelsOnCustom(bool value) async {
    final box = _box;
    if (box != null) {
      await box.put(_hideLabelsKey, value);
    } else {
      _memoryHideLabels = value;
    }
    revision.value++;
  }

  static bool isSurfaceEnabled(CustomPosterSurface surface) {
    _refreshCache();
    return _cachedSurfaces.contains(surface);
  }

  /// The pattern a surface should use, or an empty string when the feature,
  /// that surface, or the pattern itself is off. Resolvers short-circuit on
  /// empty, so no network request is made for a disabled surface.
  static String patternForSurface(CustomPosterSurface surface) {
    if (!enabled) return '';
    if (!isSurfaceEnabled(surface)) return '';
    return pattern;
  }

  static Future<void> setPattern(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      await clearPattern();
      return;
    }
    final box = _box;
    if (box != null) {
      await box.put(_patternKey, trimmed);
    } else {
      _memoryPattern = trimmed;
    }
    revision.value++;
  }

  static Future<void> clearPattern() async {
    final box = _box;
    if (box != null) {
      await box.delete(_patternKey);
    } else {
      _memoryPattern = null;
    }
    revision.value++;
  }

  static Future<void> setEnabled(bool value) async {
    final box = _box;
    if (box != null) {
      await box.put(_enabledKey, value);
    } else {
      _memoryEnabled = value;
    }
    revision.value++;
  }

  static Future<void> setSurfaceEnabled(
    CustomPosterSurface surface,
    bool value,
  ) async {
    final updated = enabledSurfaces..toggle(surface, value);
    final keys = [for (final s in updated) s.key];
    final box = _box;
    if (box != null) {
      await box.put(_surfacesKey, keys);
    } else {
      _memorySurfaces = updated;
    }
    revision.value++;
  }

  /// Clear the pattern and restore every surface. Used by the section's
  /// Reset action, and by tests for isolation.
  static Future<void> reset() async {
    final box = _box;
    if (box != null) {
      await box.deleteAll([
        _patternKey,
        _enabledKey,
        _surfacesKey,
        _hideLabelsKey,
      ]);
    }
    _memoryPattern = null;
    _memoryEnabled = true;
    _memorySurfaces = null;
    _memoryHideLabels = null;
    revision.value++;
  }

  /// Test-only: drop the in-memory copy without touching Hive.
  @visibleForTesting
  static void resetMemoryForTest() {
    _memoryPattern = null;
    _memoryEnabled = true;
    _memorySurfaces = null;
    _memoryHideLabels = null;
    revision.value++;
  }
}

extension on Set<CustomPosterSurface> {
  void toggle(CustomPosterSurface surface, bool value) {
    if (value) {
      add(surface);
    } else {
      remove(surface);
    }
  }
}
