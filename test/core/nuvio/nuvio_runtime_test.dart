import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';

Future<String> _readAssetFile(String path) => File(path).readAsString();

void main() {
  group('NuvioRuntime', () {
    test('executes Promise .then() module.exports scraper with fetch, headers, redirect, console & crypto/cheerio', () async {
      final runtime = NuvioRuntime(
        assetLoader: _readAssetFile,
        useBackgroundIsolate: false,
        httpHandler: (req, _) async {
          if (req.url == 'https://api.test/tv/1399/2/5') {
            return const NuvioHttpResponse(
              status: 302,
              url: 'https://cdn.test/embed',
              redirected: true,
              headers: {'x-request-check': 'ok'},
              body: '<div id="s" data-url="https://video.test/master.m3u8">1080p</div>',
            );
          }
          return NuvioHttpResponse(
            status: 404,
            url: req.url,
            body: 'not found',
          );
        },
      );

      const script = r'''
const cheerio = require('cheerio');
const CryptoJS = require('crypto-js');

module.exports = {
  getStreams: function (tmdbId, mediaType, season, episode) {
    console.log('fetching', tmdbId, mediaType, season, episode);
    const sig = CryptoJS.MD5(tmdbId).toString(CryptoJS.enc.Hex);
    const encoded = btoa(mediaType + ':' + season + ':' + episode);
    const u = new URL('https://api.test/' + mediaType + '/' + tmdbId + '/' + season + '/' + episode);
    return fetch(u.toString(), {
      headers: { 'X-Custom': atob(encoded) }
    })
      .then(function (resp) {
        console.warn('redirected', resp.redirected, resp.url);
        return resp.text().then(function (html) {
          const $ = cheerio.load(html);
          const url = $('#s').attr('data-url');
          return [{
            name: 'Fixture',
            title: $('#s').text() + ' ' + sig.slice(0, 4),
            url: url,
            quality: '1080p',
            headers: {
              'Referer': resp.url,
              'User-Agent': 'FixtureUA/1.0'
            }
          }];
        });
      });
  }
};
''';

      final res = await runtime.execute(
        scriptCode: script,
        tmdbId: '1399',
        mediaType: 'series',
        season: 2,
        episode: 5,
      );

      expect(res.ok, isTrue, reason: res.error);
      expect(res.rawStreams, hasLength(1));
      expect(res.rawStreams.single['url'], 'https://video.test/master.m3u8');
      expect(res.rawStreams.single['headers'], {
        'Referer': 'https://cdn.test/embed',
        'User-Agent': 'FixtureUA/1.0',
      });
      expect(
        res.logs.map((l) => '${l.level}:${l.message}'),
        containsAll([
          'log:fetching 1399 tv 2 5',
          'warn:redirected true https://cdn.test/embed',
        ]),
      );
    });

    test(
      'supports global getStreams fallback without module.exports',
      () async {
        final runtime = NuvioRuntime(
          assetLoader: _readAssetFile,
          useBackgroundIsolate: false,
        );

        const script = '''
function getStreams(tmdbId, mediaType) {
  return [{ name: 'Global', url: 'https://cdn.test/' + mediaType + '/' + tmdbId + '.mp4' }];
}
''';

        final res = await runtime.execute(
          scriptCode: script,
          tmdbId: '550',
          mediaType: 'movie',
        );
        expect(res.ok, isTrue, reason: res.error);
        expect(res.rawStreams.single['url'], 'https://cdn.test/movie/550.mp4');
      },
    );

    test(
      'contains syntax errors, thrown exceptions, and timeouts cleanly',
      () async {
        final runtime = NuvioRuntime(
          assetLoader: _readAssetFile,
          useBackgroundIsolate: false,
        );

        final syntaxRes = await runtime.execute(
          scriptCode: 'function broken( {',
          tmdbId: '550',
          mediaType: 'movie',
        );
        expect(syntaxRes.ok, isFalse);
        expect(syntaxRes.rawStreams, isEmpty);
        expect(syntaxRes.error, isNotEmpty);

        final throwRes = await runtime.execute(
          scriptCode: '''
        module.exports = {
          getStreams() {
            console.error('about to fail');
            throw new Error('boom!');
          }
        };
        ''',
          tmdbId: '550',
          mediaType: 'movie',
        );
        expect(throwRes.ok, isFalse);
        expect(throwRes.rawStreams, isEmpty);
        expect(throwRes.error, contains('boom!'));
        expect(throwRes.logs.map((l) => l.message), contains('about to fail'));

        final timeoutRes = await runtime.execute(
          scriptCode: '''
        module.exports = {
          getStreams() {
            return new Promise(function () {});
          }
        };
        ''',
          tmdbId: '550',
          mediaType: 'movie',
          timeout: const Duration(milliseconds: 80),
        );
        expect(timeoutRes.ok, isFalse);
        expect(timeoutRes.timedOut, isTrue);
        expect(timeoutRes.rawStreams, isEmpty);
      },
    );
  });

  group('NuvioProvider parallel execution', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('nuvio_prov_test_');
      Hive.init(tempDir.path);
    });

    tearDown(() async {
      await Hive.close();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('executes enabled scrapers in parallel without blocking on slow or failing scraper', () async {
      final store = NuvioScriptStore(directoryProvider: () async => tempDir);
      final mgr = NuvioManager(scriptStore: store);
      await mgr.init();

      const repoId = 'repo1';
      final slow = NuvioScraper(
        uid: '$repoId:slow',
        repoId: repoId,
        manifestId: 'slow',
        name: 'SlowHang',
        scriptUrl: 'https://repo.test/slow.js',
        filename: 'slow.js',
        supportedTypes: const ['movie'],
        updatedAtMs: 1,
      );
      final crashing = NuvioScraper(
        uid: '$repoId:crash',
        repoId: repoId,
        manifestId: 'crash',
        name: 'Crasher',
        scriptUrl: 'https://repo.test/crash.js',
        filename: 'crash.js',
        supportedTypes: const ['movie'],
        updatedAtMs: 1,
      );
      final fast = NuvioScraper(
        uid: '$repoId:fast',
        repoId: repoId,
        manifestId: 'fast',
        name: 'FastOK',
        scriptUrl: 'https://repo.test/fast.js',
        filename: 'fast.js',
        supportedTypes: const ['movie'],
        updatedAtMs: 1,
      );

      await Hive.box<Map>(NuvioManager.scrapersBoxName).putAll({
        slow.uid: slow.toMap(),
        crashing.uid: crashing.toMap(),
        fast.uid: fast.toMap(),
      });
      await store.writeScript(
        slow.uid,
        'module.exports = { getStreams: () => new Promise(() => {}) };',
      );
      await store.writeScript(
        crashing.uid,
        'module.exports = { getStreams: () => { throw new Error("fail"); } };',
      );
      await store.writeScript(fast.uid, '''
          module.exports = {
            getStreams: () => [{
              name: "FastMirror",
              url: "https://cdn.example.com/ok.m3u8",
              quality: "1080p",
              headers: { "Origin": "https://cdn.example.com" }
            }]
          };
          ''');
      await mgr.init();

      final runtime = NuvioRuntime(
        assetLoader: _readAssetFile,
        useBackgroundIsolate: false,
        defaultTimeout: const Duration(milliseconds: 120),
      );
      final provider = NuvioProvider(manager: mgr, runtime: runtime);

      final firstPartialSw = Stopwatch()..start();
      Duration? partialAt;
      final streams = await provider.fetchStreamsForTmdb(
        const NuvioTmdbQuery(tmdbId: '550', mediaType: 'movie'),
        perScraperTimeout: const Duration(milliseconds: 150),
        onPartialStreams: (batch) {
          partialAt ??= firstPartialSw.elapsed;
        },
      );

      expect(partialAt, isNotNull);
      expect(streams, hasLength(1));
      expect(streams.single.url, 'https://cdn.example.com/ok.m3u8');
      expect(streams.single.headers, {'Origin': 'https://cdn.example.com'});
    });

    test('honors dynamic maxConcurrentProvider changes across parallel runs', () async {
      var limit = 2;
      var entered = 0;
      var maxSimultaneous = 0;
      final inFlightGates = List.generate(4, (_) => Completer<void>());
      final gatedRuntime = NuvioRuntime(
        assetLoader: _readAssetFile,
        useBackgroundIsolate: false,
        maxConcurrentProvider: () => limit,
        httpHandler: (req, _) async {
          final idx = int.parse(req.url.split('/').last);
          entered++;
          if (entered > maxSimultaneous) maxSimultaneous = entered;
          await inFlightGates[idx].future;
          entered--;
          return const NuvioHttpResponse(
            status: 200,
            url: 'https://ok.test',
            body: 'https://cdn.test/s.m3u8',
          );
        },
      );

      final runs = List.generate(
        4,
        (i) => gatedRuntime.execute(
          scriptCode: '''
            module.exports = {
              getStreams: function() {
                return fetch('https://gate2.test/$i').then(function(r) { return r.text(); }).then(function(u) {
                  return [{ name: 'G$i', url: u }];
                });
              }
            };
          ''',
          tmdbId: '550',
          mediaType: 'movie',
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(entered, 2);
      expect(maxSimultaneous, 2);

      for (final g in inFlightGates) {
        g.complete();
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      final results = await Future.wait(runs);
      expect(results.every((r) => r.ok && r.rawStreams.length == 1), isTrue);
      expect(maxSimultaneous, 2);

      // Increasing limit dynamically allows more concurrent runs without recreating NuvioRuntime.
      limit = 4;
      entered = 0;
      maxSimultaneous = 0;
      for (var i = 0; i < inFlightGates.length; i++) {
        inFlightGates[i] = Completer<void>();
      }
      final expandedRuns = List.generate(
        4,
        (i) => gatedRuntime.execute(
          scriptCode: '''
            module.exports = {
              getStreams: function() {
                return fetch('https://gate3.test/$i').then(function(r) { return r.text(); }).then(function(u) {
                  return [{ name: 'E$i', url: u }];
                });
              }
            };
          ''',
          tmdbId: '550',
          mediaType: 'movie',
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(entered, 4);
      expect(maxSimultaneous, 4);
      for (final g in inFlightGates) {
        g.complete();
      }
      await Future.wait(expandedRuns);
    });
  });
}
