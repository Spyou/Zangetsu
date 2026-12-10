import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('all supported ARBs translate Glass settings and placeholders', () {
    for (final locale in [
      'ar', 'de', 'en', 'es', 'fr', 'id', 'it', 'ja', 'pt', 'tr', 'zh', 'zh_TW',
    ]) {
      final arb = jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
          as Map<String, dynamic>;
      for (final key in [
        'playerUiStyle', 'playerUiClassic', 'playerUiGlassDock',
        'playerGlassBlur', 'playerGlassBlurHelp', 'playerGlassLive',
      ]) {
        expect(arb[key], isA<String>().having((value) => value.trim(), key, isNotEmpty),
            reason: locale);
      }
      expect(arb['playerGlassEndsAt'], contains('{time}'), reason: locale);
      expect(arb['playerGlassEpisode'], contains('{episode}'), reason: locale);
    }
  });
}
