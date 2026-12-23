import 'package:hive/hive.dart';

/// Remembers which repo an extension was installed from (`pkg -> repo base
/// URL`). An installed APK doesn't say, and the sources screens group by it.
///
/// Best-effort, like the icon store: without an entry the screen looks the
/// extension up in the added repos instead.
class SourceOriginStore {
  static const String boxName = 'source_origins';

  static Box<String>? get _box =>
      Hive.isBoxOpen(boxName) ? Hive.box<String>(boxName) : null;

  static String? repoFor(String pkg) => _box?.get(pkg);

  static void record(String pkg, String repoBaseUrl) {
    if (pkg.isEmpty || repoBaseUrl.isEmpty || repoFor(pkg) == repoBaseUrl) {
      return;
    }
    _box?.put(pkg, repoBaseUrl);
  }
}
