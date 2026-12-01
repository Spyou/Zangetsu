import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/provider/cs_repo_url.dart';

/// Pasted repo links rarely arrive clean. These pin the tidy-up applied before
/// a repo is fetched — modelled on CloudStream's `RepositoryManager.parseRepoUrl`
/// (verified against their source) but never rejecting, so no link that worked
/// before can stop working.
void main() {
  Future<String> resolve(String raw, String? location) =>
      resolveCsRepoUrl(raw, probe: (_) async => location);

  group('leaves a good URL alone', () {
    test('https passes through untouched', () {
      const u = 'https://raw.githubusercontent.com/user/repo/builds/repo.json';
      expect(normalizeCsRepoUrl(u), u);
    });

    test('http is NOT upgraded — the scheme is the user\'s choice', () {
      // Whether cleartext is allowed at all is a separate (security) decision;
      // silently rewriting it here would hide which one was actually used.
      const u = 'http://example.com/repo.json';
      expect(normalizeCsRepoUrl(u), u);
    });

    test('query strings and ports survive', () {
      const u = 'https://example.com:8443/repo.json?ref=main&x=1';
      expect(normalizeCsRepoUrl(u), u);
    });
  });

  group('paste hygiene', () {
    test('whitespace and newlines around the link', () {
      expect(
        normalizeCsRepoUrl('  https://example.com/repo.json \n'),
        'https://example.com/repo.json',
      );
    });

    test('Discord/markdown angle brackets that suppress link previews', () {
      expect(
        normalizeCsRepoUrl('<https://example.com/repo.json>'),
        'https://example.com/repo.json',
      );
    });

    test('quotes, including smart quotes from docs and chat', () {
      for (final q in [
        '"https://example.com/repo.json"',
        "'https://example.com/repo.json'",
        '`https://example.com/repo.json`',
        '“https://example.com/repo.json”',
      ]) {
        expect(normalizeCsRepoUrl(q), 'https://example.com/repo.json');
      }
    });

    test('a full stop dragged in from the end of a sentence', () {
      expect(
        normalizeCsRepoUrl('https://example.com/repo.json.'),
        'https://example.com/repo.json',
      );
    });

    test('a closing bracket is kept when something opened it', () {
      // Legitimately part of the URL — dropping it would break the link.
      const u = 'https://example.com/repo_(v2).json';
      expect(normalizeCsRepoUrl(u), u);
    });

    test('an unmatched closing bracket from "(see https://…)" is dropped', () {
      expect(
        normalizeCsRepoUrl('https://example.com/repo.json)'),
        'https://example.com/repo.json',
      );
    });

    test('invisible zero-width characters copied from a web page', () {
      expect(
        normalizeCsRepoUrl('https://example.com/repo.json​'),
        'https://example.com/repo.json',
      );
    });
  });

  group("CloudStream's own link formats", () {
    test('cloudstreamrepo:// becomes https', () {
      expect(
        normalizeCsRepoUrl('cloudstreamrepo://example.com/repo.json'),
        'https://example.com/repo.json',
      );
    });

    test('https://cs.repo/? prefix is stripped', () {
      expect(
        normalizeCsRepoUrl('https://cs.repo/?example.com/repo.json'),
        'https://example.com/repo.json',
      );
    });

    test('cs.repo without the question mark', () {
      expect(
        normalizeCsRepoUrl('https://cs.repo/example.com/repo.json'),
        'https://example.com/repo.json',
      );
    });

    test('a prefix wrapping a full URL keeps that URL"s scheme', () {
      expect(
        normalizeCsRepoUrl('cloudstreamrepo://http://example.com/repo.json'),
        'http://example.com/repo.json',
      );
    });
  });

  group('missing scheme', () {
    test('a host gets https:// — the most common paste', () {
      expect(
        normalizeCsRepoUrl('raw.githubusercontent.com/u/r/repo.json'),
        'https://raw.githubusercontent.com/u/r/repo.json',
      );
    });

    test('host:port too', () {
      expect(
        normalizeCsRepoUrl('192.168.1.5:8080/repo.json'),
        'https://192.168.1.5:8080/repo.json',
      );
    });

    test('a word that is not a host is left alone, not turned into a URL', () {
      // Would otherwise become https://notaurl and fail confusingly rather than
      // failing as the nonsense it is.
      expect(normalizeCsRepoUrl('notaurl'), 'notaurl');
      expect(normalizeCsRepoUrl('some/path/only'), 'some/path/only');
    });
  });

  group('never rejects', () {
    test('empty and whitespace-only input come back empty', () {
      expect(normalizeCsRepoUrl(''), '');
      expect(normalizeCsRepoUrl('   '), '');
    });

    test('junk is returned unchanged so the caller reports its own error', () {
      expect(normalizeCsRepoUrl('¯\\_(ツ)_/¯'), '¯\\_(ツ)_/¯');
    });
  });

  group('resolving a repo URL', () {
    test('a direct https URL passes through without a lookup', () async {
      var probed = false;
      const url = 'https://raw.githubusercontent.com/u/r/repo.json';
      final out = await resolveCsRepoUrl(
        url,
        probe: (_) async {
          probed = true;
          return null;
        },
      );
      expect(out, url);
      expect(probed, isFalse);
    });

    test('a direct http URL keeps its scheme', () async {
      const url = 'http://example.com/repo.json';
      expect(await resolve(url, null), url);
    });

    test('cloudstreamrepo:// is normalized before fetching', () async {
      expect(
        await resolve(
          'cloudstreamrepo://example.com/repo.json',
          'https://unused.example',
        ),
        'https://example.com/repo.json',
      );
    });

    test('https://cs.repo/? is normalized before fetching', () async {
      expect(
        await resolve(
          'https://cs.repo/?example.com/repo.json',
          'https://unused.example',
        ),
        'https://example.com/repo.json',
      );
    });
  });

  group('short codes', () {
    test('a bare code resolves through the Location header', () async {
      const target = 'https://example.com/repo.json';
      expect(
        await resolveCsRepoUrl('examplecode', probe: (_) async => target),
        target,
      );
    });

    test('surrounding whitespace is trimmed before the lookup', () async {
      String? seen;
      await resolveCsRepoUrl(
        '  othercode \n',
        probe: (code) async {
          seen = code;
          return 'https://example.com/p.json';
        },
      );
      expect(seen, 'othercode');
    });

    test('case is preserved — cutt.ly codes are case sensitive', () async {
      String? seen;
      await resolveCsRepoUrl(
        'MegaRepo',
        probe: (code) async {
          seen = code;
          return 'https://example.com/repo.json';
        },
      );
      expect(seen, 'MegaRepo');
    });

    test('the ! prefix is passed through for the py.md form', () async {
      String? seen;
      final out = await resolveCsRepoUrl(
        '!othercode',
        probe: (code) async {
          seen = code;
          return 'https://example.com/p.json';
        },
      );
      expect(seen, '!othercode');
      expect(out, 'https://example.com/p.json');
    });
  });

  group('bad short codes', () {
    Future<void> expectRejected(String code, String? location) async {
      await expectLater(
        resolveCsRepoUrl(code, probe: (_) async => location),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.reason,
            'reason',
            'the code did not lead to a repository URL',
          ),
        ),
      );
    }

    test('a 404 redirect target is rejected', () async {
      await expectRejected('missing', 'https://cutt.ly/404');
      await expectRejected('missing', 'https://cutt.ly/404/not-found');
    });

    test('cutt.ly pointing at itself is rejected', () async {
      await expectRejected('missing', 'https://cutt.ly');
      await expectRejected('missing', 'https://cutt.ly/');
    });

    test('a missing Location header is rejected', () async {
      await expectRejected('missing', null);
    });

    test('an empty Location header is rejected', () async {
      await expectRejected('missing', '   ');
    });

    test('a non-http(s) target is rejected', () async {
      await expectRejected('missing', 'javascript:alert(1)');
    });

    test('a word that is neither URL nor short code is rejected', () async {
      await expectLater(
        resolveCsRepoUrl('some/path/only', probe: (_) async => null),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.reason,
            'reason',
            'that is not a repository URL or shortcode',
          ),
        ),
      );
    });

    test('empty input is rejected with a prompt', () async {
      await expectLater(
        resolveCsRepoUrl('   ', probe: (_) async => null),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.toString(),
            'message',
            'Enter a repository URL or shortcode.',
          ),
        ),
      );
    });
  });

  group('short code lookup failures', () {
    test('a timeout becomes a clear short-code error', () async {
      await expectLater(
        resolveCsRepoUrl(
          'examplecode',
          probe: (_) async => throw TimeoutException('slow'),
        ),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.reason,
            'reason',
            'the lookup timed out',
          ),
        ),
      );
    });

    test('a network error becomes a clear short-code error', () async {
      await expectLater(
        resolveCsRepoUrl(
          'examplecode',
          probe: (_) async => throw const SocketException('offline'),
        ),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.reason,
            'reason',
            'network error',
          ),
        ),
      );
    });

    test('any other lookup failure is surfaced too', () async {
      await expectLater(
        resolveCsRepoUrl(
          'examplecode',
          probe: (_) async => throw Exception('boom'),
        ),
        throwsA(
          isA<CsRepoShortcodeException>().having(
            (e) => e.reason,
            'reason',
            'the lookup failed',
          ),
        ),
      );
    });
  });

  group('duplicate check after resolution', () {
    test('a code resolving to an installed repo is a duplicate', () async {
      final repos = <Map<dynamic, dynamic>>[
        {'url': 'https://example.com/repo.json'},
      ];
      final resolved = await resolveCsRepoUrl(
        'examplecode',
        probe: (_) async => 'https://example.com/repo.json',
      );
      expect(csRepoUrlIsInstalled(repos, resolved), isTrue);
    });

    test('a code resolving elsewhere is not a duplicate', () async {
      final repos = <Map<dynamic, dynamic>>[
        {'url': 'https://example.com/repo.json'},
      ];
      final resolved = await resolveCsRepoUrl(
        'othercode',
        probe: (_) async => 'https://other.example/repo.json',
      );
      expect(csRepoUrlIsInstalled(repos, resolved), isFalse);
    });
  });
}
