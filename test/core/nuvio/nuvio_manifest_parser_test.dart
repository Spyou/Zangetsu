import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';

void main() {
  group('NuvioManifestParser', () {
    test('parses object manifest with relative and absolute filename URLs', () {
      const manifestUrl =
          'https://raw.githubusercontent.com/yoruix/nuvio-providers/main/manifest.json';
      const raw = '''
      {
        "name": "Yoruix Repo",
        "version": "1.2.0",
        "author": "yoruix",
        "description": "Sample repo",
        "scrapers": [
          {
            "id": "vidsrc",
            "name": "VidSrc",
            "filename": "providers/vidsrc.js",
            "version": "1.0.3",
            "supportedTypes": ["movie", "series"],
            "enabled": true
          },
          {
            "id": "cdn-abs",
            "name": "CDN Direct",
            "filename": "https://cdn.example.com/scripts/direct.js",
            "version": "2.0.0",
            "supportedTypes": ["tv"],
            "enabled": false
          }
        ]
      }
      ''';

      final parsed = NuvioManifestParser.parse(raw, manifestUrl: manifestUrl);
      expect(parsed.repo.name, 'Yoruix Repo');
      expect(parsed.repo.version, '1.2.0');
      expect(parsed.repo.author, 'yoruix');
      expect(parsed.repo.manifestUrl, manifestUrl);
      expect(parsed.scrapers, hasLength(2));

      final s0 = parsed.scrapers[0];
      expect(s0.manifestId, 'vidsrc');
      expect(s0.uid, '${parsed.repo.id}:vidsrc');
      expect(
        s0.scriptUrl,
        'https://raw.githubusercontent.com/yoruix/nuvio-providers/main/providers/vidsrc.js',
      );
      expect(s0.enabled, isTrue);
      expect(s0.supportsMediaType('movie'), isTrue);
      expect(s0.supportsMediaType('tv'), isTrue);
      expect(s0.supportsMediaType('series'), isTrue);

      final s1 = parsed.scrapers[1];
      expect(s1.scriptUrl, 'https://cdn.example.com/scripts/direct.js');
      expect(s1.enabled, isFalse);
      expect(s1.supportsMediaType('series'), isTrue);
      expect(s1.supportsMediaType('movie'), isFalse);
    });

    test('parses root JSON array manifest and missing optional fields', () {
      const manifestUrl = 'https://example.com/nuvio/manifest.json';
      const raw = '''
      [
        {
          "name": "Minimal",
          "filename": "./min.js"
        }
      ]
      ''';

      final parsed = NuvioManifestParser.parse(raw, manifestUrl: manifestUrl);
      expect(parsed.repo.name, 'example.com');
      expect(parsed.scrapers, hasLength(1));
      final s = parsed.scrapers.single;
      expect(s.name, 'Minimal');
      expect(s.manifestId, 'minimal');
      expect(s.version, '');
      expect(s.supportedTypes, isEmpty);
      expect(s.enabled, isTrue);
      expect(s.supportsMediaType('movie'), isTrue);
      expect(s.supportsMediaType('tv'), isTrue);
      expect(s.scriptUrl, 'https://example.com/nuvio/min.js');
    });

    test('deduplicates duplicate scraper IDs inside one manifest', () {
      const raw = '''
      {
        "name": "Dupes",
        "scrapers": [
          {"id": "dup", "name": "First", "filename": "a.js"},
          {"id": "dup", "name": "Second", "filename": "b.js"}
        ]
      }
      ''';

      final parsed = NuvioManifestParser.parse(
        raw,
        manifestUrl: 'https://repo.example.com/manifest.json',
      );
      expect(parsed.scrapers, hasLength(1));
      expect(parsed.scrapers.single.name, 'First');
    });

    test(
      'assigns collision-safe uid across two repos with same scraper ID',
      () {
        const raw = '[{"id":"shared","name":"Shared","filename":"s.js"}]';
        final a = NuvioManifestParser.parse(
          raw,
          manifestUrl: 'https://one.example.com/manifest.json',
        );
        final b = NuvioManifestParser.parse(
          raw,
          manifestUrl: 'https://two.example.com/manifest.json',
        );
        expect(a.scrapers.single.manifestId, b.scrapers.single.manifestId);
        expect(a.repo.id, isNot(equals(b.repo.id)));
        expect(a.scrapers.single.uid, isNot(equals(b.scrapers.single.uid)));
      },
    );

    test(
      'throws NuvioManifestException on malformed JSON or empty scrapers',
      () {
        expect(
          () => NuvioManifestParser.parse(
            '{bad json',
            manifestUrl: 'https://example.com/manifest.json',
          ),
          throwsA(isA<NuvioManifestException>()),
        );
        expect(
          () => NuvioManifestParser.parse(
            '{"name":"Empty","scrapers":[]}',
            manifestUrl: 'https://example.com/manifest.json',
          ),
          throwsA(isA<NuvioManifestException>()),
        );
        expect(
          () => NuvioManifestParser.parse(
            '[]',
            manifestUrl: 'ftp://invalid.example.com/manifest.json',
          ),
          throwsA(isA<NuvioManifestException>()),
        );
      },
    );
  });
}
