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
  const keys = [
    'seekbarStyle',
    'seekbarStyleWavy',
    'seekbarStyleNormal',
  ];

  test('all 12 ARB files define localized seekbar style keys', () {
    for (final locale in locales) {
      final file = File('lib/l10n/app_$locale.arb');
      expect(file.existsSync(), isTrue, reason: 'Missing ${file.path}');
      final data =
          jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      for (final key in keys) {
        final value = data[key];
        expect(
          value is String && value.trim().isNotEmpty,
          isTrue,
          reason: 'Missing or empty "$key" in ${file.path}',
        );
      }
    }
  });
}
