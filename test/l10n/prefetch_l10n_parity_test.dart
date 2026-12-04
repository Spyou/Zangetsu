import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const locales = [
    'en',
    'ar',
    'de',
    'es',
    'fr',
    'id',
    'it',
    'ja',
    'pt',
    'tr',
    'zh',
    'zh_TW',
  ];

  const requiredKeys = [
    'bufferSectionPrefetch',
    'prefetchOnTitleOpen',
    'prefetchOnTitleOpenDescription',
    'precachePrefetchedLink',
    'precachePrefetchedLinkDescription',
    'prefetchNextEpisode',
    'prefetchNextEpisodeDescription',
    'cacheNextEpisodeEarly',
    'cacheNextEpisodeEarlyDescription',
    'showNextEpisodePopup',
    'showNextEpisodePopupDescription',
    'nextEpisodeCountdown',
    'nextEpisodeCountdownDescription',
    'nextUpHeader',
    'nextUpFindingLink',
    'nextUpBufferingSource',
    'nextUpBuffering',
    'nextUpReadySource',
    'nextUpReady',
    'nextUpEpisodePrefix',
  ];

  test('all 12 supported locales contain non-empty prefetch l10n keys', () {
    for (final locale in locales) {
      final file = File('lib/l10n/app_$locale.arb');
      expect(file.existsSync(), isTrue, reason: 'Missing ARB for $locale');
      final decoded =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final key in requiredKeys) {
        final value = decoded[key];
        expect(
          value,
          isA<String>(),
          reason: '$locale missing $key',
        );
        expect(
          (value as String).trim(),
          isNotEmpty,
          reason: '$locale has empty $key',
        );
      }
    }
  });
}
