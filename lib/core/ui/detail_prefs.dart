import 'package:hive/hive.dart';
import 'package:watch_app/core/hive/safe_box.dart';

/// Detail-screen behaviour, all off by default: whether episode/chapter lists
/// open reversed (newest first), and whether the page opens on that list rather
/// than Overview. Both only set what a detail screen starts with; the reverse
/// button and the tabs keep working as-is.
class DetailPrefs {
  static const String boxName = 'ui_prefs';
  static const String _reverseKey = 'reverseEpisodesDefault';
  static const String _openOnEpisodesKey = 'openDetailOnEpisodes';

  static bool reverseEpisodesDefault = false;
  static bool openOnEpisodes = false;

  /// Tab a detail screen opens on. A caller that asks for one (a comment
  /// notification) always gets it; the setting only replaces the default.
  static int startTab(int? requested) => requested ?? (openOnEpisodes ? 1 : 0);

  static Future<Box> _open() async => Hive.isBoxOpen(boxName)
      ? Hive.box(boxName)
      : await openBoxSafely(boxName);

  static Future<void> init() async {
    final box = await _open();
    reverseEpisodesDefault = box.get(_reverseKey, defaultValue: false) as bool;
    openOnEpisodes = box.get(_openOnEpisodesKey, defaultValue: false) as bool;
  }

  static Future<void> setReverseEpisodesDefault(bool value) async {
    reverseEpisodesDefault = value;
    await (await _open()).put(_reverseKey, value);
  }

  static Future<void> setOpenOnEpisodes(bool value) async {
    openOnEpisodes = value;
    await (await _open()).put(_openOnEpisodesKey, value);
  }
}
