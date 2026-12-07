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
    'nuvioPlugins',
    'nuvioPluginsDesc',
    'nuvioScraperCount',
    'nuvioGlobalToggle',
    'nuvioGlobalToggleSubtitle',
    'nuvioAddRepoHint',
    'nuvioManifestUrlLabel',
    'nuvioRepoEmpty',
    'nuvioRepoRefreshFailed',
    'nuvioRepoRefreshed',
    'nuvioRepoAdded',
    'nuvioConfirmRemoveRepo',
    'nuvioTestPlugin',
    'nuvioTesterTitle',
    'nuvioSourceModeInstalled',
    'nuvioSourceModeDirectUrl',
    'nuvioSelectScraper',
    'nuvioScriptUrlLabel',
    'nuvioTmdbIdLabel',
    'nuvioMediaTypeTv',
    'nuvioEpisodeLabel',
    'nuvioRunTest',
    'nuvioRunningTest',
    'nuvioStreamsSummary',
    'nuvioNoStreamsReturned',
    'nuvioConsoleLogs',
    'nuvioNoConsoleLogs',
    'nuvioHeadersLabel',
    'nuvioQualityUnknown',
    'nuvioTimedOut',
    'nuvioBetaBadge',
    'nuvioGroupByRepoToggle',
    'nuvioGroupByRepoSubtitle',
    'nuvioStremioModeToggle',
    'nuvioStremioModeSubtitle',
    'nuvioRepoPluginCount',
    'nuvioSettingsLabel',
    'nuvioReposLabel',
    'nuvioStatRepos',
    'nuvioStatActive',
    'nuvioStatPlugins',
    'nuvioConcurrencyToggle',
    'nuvioConcurrencySubtitle',
    'nuvioConcurrencyDecrease',
    'nuvioConcurrencyIncrease',
  ];

  Set<String> extractPlaceholders(String value) =>
      RegExp(r'\{([a-zA-Z0-9_]+)\}')
          .allMatches(value)
          .map((m) => m.group(1)!)
          .toSet();

  test(
    'all 12 ARB files define every Nuvio UI key and matching placeholders',
    () {
      final enRaw = jsonDecode(
        File('lib/l10n/app_en.arb').readAsStringSync(),
      ) as Map<String, dynamic>;

      for (final locale in locales) {
        final file = File('lib/l10n/app_$locale.arb');
        expect(file.existsSync(), isTrue, reason: 'Missing ${file.path}');
        final data =
            jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;

        for (final key in requiredKeys) {
          final val = data[key];
          expect(val, isA<String>(), reason: '$locale missing string key $key');
          expect(
            (val as String).trim(),
            isNotEmpty,
            reason: '$locale has empty string for $key',
          );
          expect(
            extractPlaceholders(val),
            equals(extractPlaceholders(enRaw[key] as String)),
            reason: '$locale placeholder mismatch for $key',
          );
        }
      }
    },
  );
}
