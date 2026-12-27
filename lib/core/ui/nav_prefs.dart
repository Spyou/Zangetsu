import 'package:flutter/foundation.dart';
import 'package:hive/hive.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:watch_app/core/hive/safe_box.dart';

/// A tab the phone dock can show.
///
/// A STABLE identity, deliberately not a position. The shell used to key
/// everything off the slot number (`_index == 4` meant Settings, `== 1` meant
/// Schedule), which is fine while the five tabs are hardcoded and wrong the
/// moment the user can reorder or hide them.
enum DockTab {
  home('Home'),
  myList('My List'),
  downloads('Downloads'),
  history('History'),
  sources('Sources'),
  search('Search'),
  profile('Profile');

  const DockTab(this.label);

  /// What the dock prints under the icon.
  final String label;

  /// Profile is the only way into Settings — and Settings is where this very
  /// list is edited. Hiding it would strand the user with no way back, so it
  /// is pinned: always present, never reorderable off the end.
  bool get isPinned => this == DockTab.profile;
}

enum NavBarStyle { dock, liquid, pill }

/// Which tabs the phone dock shows, and in what order.
///
/// Phone only — the TV rail ([RootShellTv]) has its own fixed list and is
/// untouched by this.
class NavPrefs extends ChangeNotifier {
  static const String boxName = 'nav_prefs';
  static const String _tabsKey = 'tabs';
  static const String _startKey = 'start';
  static const String _keepDockExpandedKey = 'keepDockExpanded';
  static const String _styleKey = 'style';
  static const String _newUserKey = 'newUserDefaults';
  static const String _pillHapticsKey = 'pillHaptics';
  static const String _glassTintKey = 'glassTint';
  static const String _glassQualityKey = 'glassQuality';
  static const String _glassBlurKey = 'glassBlur';
  static const String _glassVisibilityKey = 'glassVisibility';
  static const double defaultGlassTint = 0.82;
  static const GlassQuality defaultGlassQuality = GlassQuality.premium;

  /// The dock is a fixed-width capsule that fits five icons; below three it
  /// looks empty and above five the labels start colliding.
  ///
  /// The cap is four, not five, because the mode switcher is drawn between
  /// the tabs as the dock's centre button and is not a [DockTab] — so the
  /// bar always renders one more icon than there are tabs.
  static const int minTabs = 3;
  static const int maxTabs = 4;

  /// What the dock shipped with, and what a corrupt or empty value falls back
  /// to. Search lives in the Home header and Schedule on the Home card row,
  /// so neither is here. Sources moved down from the Home header, where a
  /// small icon was doing the work of a destination; the mode switcher sits
  /// between My List and Sources as the dock's centre button rather than a
  /// tab, so these four names fill all five icon slots.
  static const List<DockTab> defaultTabs = [
    DockTab.home,
    DockTab.myList,
    DockTab.sources,
    DockTab.profile,
  ];

  /// Opens the box. Call once during app bootstrap before constructing.
  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await openBoxSafely(boxName);
    }
  }

  Box? get _box => Hive.isBoxOpen(boxName) ? Hive.box(boxName) : null;

  /// The user's dock, or [defaultTabs].
  ///
  /// Everything stored is re-validated on the way out rather than trusted: a
  /// value written by an older build can name a tab that no longer exists, and
  /// a half-written list could otherwise leave the app with a dock it can't
  /// navigate out of.
  List<DockTab> get tabs {
    final raw = _box?.get(_tabsKey);
    if (raw is! List || raw.isEmpty) return defaultTabs;
    final out = <DockTab>[];
    for (final name in raw) {
      final tab = DockTab.values.where((t) => t.name == name).firstOrNull;
      if (tab != null && !out.contains(tab)) out.add(tab);
    }
    return _sanitize(out);
  }

  Future<void> setTabs(List<DockTab> tabs) async {
    final clean = _sanitize(tabs);
    await _box?.put(_tabsKey, [for (final t in clean) t.name]);
    notifyListeners();
  }

  /// The tab the app lands on at launch.
  ///
  /// Validated against [tabs] on the way out rather than on the way in: a tab
  /// the user later hides would otherwise open a page the dock has no way back
  /// to. Falls back to the leftmost tab, which is where the app used to always
  /// start.
  DockTab get startTab {
    final shown = tabs;
    final saved = DockTab.values
        .where((t) => t.name == _box?.get(_startKey))
        .firstOrNull;
    return saved != null && shown.contains(saved) ? saved : shown.first;
  }

  Future<void> setStartTab(DockTab tab) async {
    await _box?.put(_startKey, tab.name);
    notifyListeners();
  }

  /// Whether the phone dock should keep its labels visible while scrolling.
  /// This is opt-in so existing installs retain the current auto-collapse.
  bool get keepDockExpanded => _box?.get(_keepDockExpandedKey) == true;

  Future<void> setKeepDockExpanded(bool value) async {
    await _box?.put(_keepDockExpandedKey, value);
    notifyListeners();
  }

  NavBarStyle get style =>
      NavBarStyle.values
          .where((value) => value.name == _box?.get(_styleKey))
          .firstOrNull ??
      defaultStyle;

  /// Pill for people who started with it. Everyone from before keeps the
  /// liquid bar they never had to choose, so an update doesn't swap it.
  NavBarStyle get defaultStyle => _box?.get(_newUserKey) == true
      ? NavBarStyle.pill
      : NavBarStyle.liquid;

  /// Call at startup while onboarding isn't finished. Kept by [reset]: it says
  /// who the user is, not what they picked.
  Future<void> startAsNewUser() async {
    if (_box?.get(_newUserKey) == true) return;
    await _box?.put(_newUserKey, true);
    notifyListeners();
  }

  Future<void> setStyle(NavBarStyle value) async {
    await _box?.put(_styleKey, value.name);
    notifyListeners();
  }

  /// Whether the Pill bar vibrates when touched. No other bar reads this.
  bool get pillHaptics => _box?.get(_pillHapticsKey) != false;

  Future<void> setPillHaptics(bool value) async {
    await _box?.put(_pillHapticsKey, value);
    notifyListeners();
  }

  /// White-to-black tint position for the phone's liquid tab bar and mode
  /// button. This remains local to the device.
  double get glassTint {
    final value = _box?.get(_glassTintKey);
    return value is num
        ? value.toDouble().clamp(0.0, 1.0).toDouble()
        : defaultGlassTint;
  }

  Future<void> setGlassTint(double value) async {
    await _box?.put(_glassTintKey, value.clamp(0.0, 1.0).toDouble());
    notifyListeners();
  }

  GlassQuality get glassQuality =>
      _box?.get(_glassQualityKey) == GlassQuality.standard.name
      ? GlassQuality.standard
      : defaultGlassQuality;

  Future<void> setGlassQuality(GlassQuality value) async {
    await _box?.put(
      _glassQualityKey,
      value == GlassQuality.standard ? value.name : defaultGlassQuality.name,
    );
    notifyListeners();
  }

  bool get glassBlurEnabled => _box?.get(_glassBlurKey) != false;

  Future<void> setGlassBlurEnabled(bool value) async {
    await _box?.put(_glassBlurKey, value);
    notifyListeners();
  }

  /// Local-only background strength for the liquid navbar; zero preserves its appearance.
  double get glassVisibility {
    final value = _box?.get(_glassVisibilityKey);
    return value is num && value.isFinite
        ? value.toDouble().clamp(0.0, 1.0).toDouble()
        : 0;
  }

  Future<void> setGlassVisibility(double value) async {
    await _box?.put(
      _glassVisibilityKey,
      value.isFinite ? value.clamp(0.0, 1.0).toDouble() : 0.0,
    );
    notifyListeners();
  }

  Future<void> reset() async {
    await _box?.delete(_tabsKey);
    await _box?.delete(_startKey);
    await _box?.delete(_keepDockExpandedKey);
    await _box?.delete(_styleKey);
    await _box?.delete(_pillHapticsKey);
    await _box?.delete(_glassTintKey);
    await _box?.delete(_glassQualityKey);
    await _box?.delete(_glassBlurKey);
    await _box?.delete(_glassVisibilityKey);
    notifyListeners();
  }

  bool get isDefault =>
      listEquals(tabs, defaultTabs) &&
      startTab == defaultTabs.first &&
      !keepDockExpanded &&
      style == defaultStyle &&
      pillHaptics &&
      glassTint == defaultGlassTint &&
      glassQuality == defaultGlassQuality &&
      glassBlurEnabled &&
      glassVisibility == 0;

  /// The validation the getter and setter both apply, exposed so the
  /// invariants can be tested without opening a Hive box.
  @visibleForTesting
  static List<DockTab> sanitizeForTest(List<DockTab> tabs) => _sanitize(tabs);

  /// Forces every invariant the dock depends on: the pinned tab is present,
  /// no duplicates, and the count is inside [minTabs]..[maxTabs]. Anything
  /// that can't be satisfied falls back to [defaultTabs] rather than leaving a
  /// dock the user can't recover from.
  static List<DockTab> _sanitize(List<DockTab> tabs) {
    final seen = <DockTab>{};
    final out = <DockTab>[
      for (final t in tabs)
        if (seen.add(t)) t,
    ];
    for (final pinned in DockTab.values.where((t) => t.isPinned)) {
      if (!out.contains(pinned)) out.add(pinned);
    }
    if (out.length > maxTabs) {
      // Drop from the end, but never the pinned tab.
      while (out.length > maxTabs) {
        final victim = out.lastWhere(
          (t) => !t.isPinned,
          orElse: () => out.last,
        );
        out.remove(victim);
      }
    }
    if (out.length < minTabs) return defaultTabs;
    return List.unmodifiable(out);
  }
}
