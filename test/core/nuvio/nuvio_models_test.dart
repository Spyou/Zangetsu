import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';

void main() {
  group('normalizeNuvioManifestUrl', () {
    const cases = {
      'example.com/repo/': 'https://example.com/repo/manifest.json',
      'https://x.io/a/manifest.json#top': 'https://x.io/a/manifest.json',
      'https://x.io/a?token=1': 'https://x.io/a/manifest.json?token=1',
      ' HTTP://X.io/Repo?token=AbC#top ':
          'http://x.io/Repo/manifest.json?token=AbC',
      'https://x.io': 'https://x.io/manifest.json',
    };
    for (final entry in cases.entries) {
      test('normalizes ${entry.key}', () {
        expect(normalizeNuvioManifestUrl(entry.key), entry.value);
      });
    }

    test('rejects blank, invalid and non-HTTP repository URLs', () {
      for (final raw in ['   ', 'https:///repo', 'ftp://example.com/repo']) {
        expect(
          () => normalizeNuvioManifestUrl(raw),
          throwsA(isA<NuvioManifestException>()),
        );
      }
    });
  });

  group('NuvioManifest.parse', () {
    const scraper = {
      'id': 's1',
      'name': 'Scraper',
      'version': '1',
      'filename': 'scraper.js',
      'ignoredKey': true,
    };
    const manifest = {
      'name': 'Repo',
      'version': '1',
      'scrapers': [scraper],
      'ignoredKey': true,
    };

    test('rejects empty required manifest fields', () {
      for (final invalid in [
        {'name': ''},
        {'version': ''},
        {'scrapers': []},
      ]) {
        expect(
          () => NuvioManifest.parse(jsonEncode({...manifest, ...invalid})),
          throwsA(isA<NuvioManifestException>()),
        );
      }
    });

    test('ignores unknown keys and fills scraper defaults', () {
      final result = NuvioManifest.parse(jsonEncode(manifest));
      expect(result.name, 'Repo');
      expect(result.version, '1');
      final info = result.scrapers.single;
      expect(info.filename, 'scraper.js');
      expect(info.supportedTypes, ['movie', 'tv']);
      expect(info.enabled, isTrue);
      expect(info.hasSettings, isFalse);
      expect(info.supportsPlatform('android'), isTrue);
      expect(info.supportsType('anime'), isFalse);
    });

    test('filters platforms case-insensitively and keeps declared types', () {
      final result = NuvioManifest.parse(
        jsonEncode({
          ...manifest,
          'scrapers': [
            {
              ...scraper,
              'supportedTypes': ['series'],
              'supportedPlatforms': ['iOS'],
            },
            {
              ...scraper,
              'id': 's2',
              'disabledPlatforms': ['Android'],
            },
          ],
        }),
      );
      final allowed = result.scrapers.first;
      expect(allowed.supportsPlatform('android'), isFalse);
      expect(allowed.supportsPlatform('IOS'), isTrue);
      expect(allowed.supportedTypes, ['series']);
      expect(allowed.supportsType('tv'), isTrue);
      expect(allowed.supportsType('movie'), isFalse);
      expect(result.scrapers.last.supportsPlatform('android'), isFalse);
    });

    test('reports malformed JSON and invalid scraper fields', () {
      for (final json in [
        '{',
        jsonEncode({
          ...manifest,
          'scrapers': [null],
        }),
        jsonEncode({
          ...manifest,
          'scrapers': [
            {...scraper, 'enabled': 1},
          ],
        }),
        jsonEncode({
          ...manifest,
          'scrapers': [
            {...scraper, 'filename': ' '},
          ],
        }),
      ]) {
        expect(
          () => NuvioManifest.parse(json),
          throwsA(isA<NuvioManifestException>()),
        );
      }
    });
  });

  test('normalizes movie and TV aliases', () {
    for (final raw in ['series', 'show', 'shows', 'tv']) {
      expect(normalizeNuvioType(raw), 'tv');
    }
    for (final raw in ['movie', 'movies', 'film']) {
      expect(normalizeNuvioType(raw), 'movie');
    }
    expect(() => normalizeNuvioType('anime'), throwsArgumentError);
  });

  test('recognizes the source and derives scraper identity', () {
    expect(isNuvioId(nuvioSourceId), isTrue);
    expect(isNuvioId('nuvio-other'), isFalse);
    expect(
      nuvioScraperUid('HTTPS://X.io/a/manifest.json', 's1'),
      'https://x.io/a/manifest.json:s1',
    );
  });
}
