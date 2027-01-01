import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/ui/detail_prefs.dart';

void main() {
  group('reverse episode list default', () {
    test('defaults to off', () {
      expect(DetailPrefs.reverseEpisodesDefault, isFalse);
    });
  });

  group('start tab', () {
    tearDown(() => DetailPrefs.openOnEpisodes = false);

    test('opens on Overview until the setting is on', () {
      expect(DetailPrefs.startTab(null), 0);
      DetailPrefs.openOnEpisodes = true;
      expect(DetailPrefs.startTab(null), 1);
    });

    test('a requested tab wins over the setting', () {
      DetailPrefs.openOnEpisodes = true;
      expect(DetailPrefs.startTab(0), 0);
      expect(DetailPrefs.startTab(2), 2);
    });
  });
}
