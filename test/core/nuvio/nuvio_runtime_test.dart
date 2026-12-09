import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/provider/js_engine.dart';

const movie = NuvioQuery(tmdbId: '42', mediaType: 'movie');
const show = NuvioQuery(tmdbId: '42', mediaType: 'tv', season: 2, episode: 1);

NuvioHttpResponse echo(NuvioHttpRequest request) => NuvioHttpResponse(
  status: 200,
  statusText: 'OK',
  url: request.url,
  body: '{"title":"Echo"}',
  headers: const {'X-Example': 'ok'},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late NuvioRuntime runtime;

  setUp(() => runtime = NuvioRuntime(fetch: (request) async => echo(request)));
  tearDown(() {
    runtime.dispose();
    JsEngine.debugRunsOffUiIsolateOverride = null;
  });

  Future<List<NuvioStream>> run(String code) =>
      runtime.run(code: code, scraperUid: 'test', query: movie);

  test(
    'runs both exports and passes the declared series and episode arguments',
    () async {
      const code = """
module.exports.getStreams = async (id,type,s,e) =>
  [{url:'https://example.test/'+id+'/'+type+'/'+s+'/'+e, title:'T'}];
""";
      expect(
        (await runtime.run(
          code: code,
          scraperUid: 'test',
          query: show,
          declaredTypes: ['series'],
        )).single.url,
        'https://example.test/42/series/2/1',
      );
      expect(
        (await run(
          code.replaceFirst('module.exports', 'globalThis'),
        )).single.url,
        'https://example.test/42/movie/null/null',
      );
    },
  );

  test('loads the permitted libraries and supplies plugin globals', () async {
    final streams = await runtime.run(
      code: """
module.exports.getStreams = () => [{
  url:'https://example.test', title:require('cheerio').load('<b>Yes</b>')('b').text(),
  quality:require('crypto-js').MD5('a').toString(),
  size:SCRAPER_SETTINGS.region, provider:SCRAPER_ID, language:TMDB_API_KEY
}];
""",
      scraperUid: 'test',
      query: movie,
      settings: {'region': 'US'},
      tmdbApiKey: 'example-key',
    );
    final stream = streams.single;
    expect(stream.title, 'Yes');
    expect(stream.quality, '0cc175b9c0f1b6a831c399e269772661');
    expect(stream.size, 'US');
    expect(stream.provider, 'test');
    expect(stream.language, 'example-key');
    expect(
      (await run(
        "module.exports.getStreams=()=>[{url:'https://example.test',title:typeof TMDB_API_KEY}]",
      )).single.title,
      'undefined',
    );
    expect(await run("require('left-pad')"), isEmpty);
  });

  test(
    'bridges fetch and supports response helpers and default User-Agent',
    () async {
      runtime.dispose();
      final calls = <NuvioHttpRequest>[];
      runtime = NuvioRuntime(
        fetch: (req) async {
          calls.add(req);
          return echo(req);
        },
      );
      final result = await run("""
module.exports.getStreams=async()=>{
  const r = await fetch('https://example.test');
  return [{url:r.url,title:(await r.json()).title,quality:r.headers.get('x-example'),size:await r.text()}];
};
""");
      expect(result.single.title, 'Echo');
      expect(result.single.quality, 'ok');
      expect(result.single.size, '{"title":"Echo"}');
      expect(
        calls.single.headers.keys.map((key) => key.toLowerCase()),
        contains('user-agent'),
      );
    },
  );

  test('drops bad results and strips Range', () async {
    expect(await run('module.exports.getStreams=()=>({})'), isEmpty);
    expect(
      await run('module.exports.getStreams=()=>{throw Error("bad")}'),
      isEmpty,
    );
    expect(
      await run(
        "module.exports.getStreams=()=>[{url:'https://example.test',title:'x'.repeat(3*1024*1024)}]",
      ),
      isEmpty,
    );
    final streams = await run("""
module.exports.getStreams=()=>[{}, {url:{url:'https://example.test'}, title:'[object Object]', headers:{rAnGe:'bytes=1-', Referer:'https://example.test'}}];
""");
    expect(streams.single.url, 'https://example.test');
    expect(streams.single.title, isEmpty);
    expect(streams.single.headers, {'Referer': 'https://example.test'});
  });

  test('cleans up abandoned timers and globals between runs', () async {
    runtime.dispose();
    final calls = <String>[];
    runtime = NuvioRuntime(
      fetch: (req) async {
        calls.add(req.url);
        return echo(req);
      },
    );
    await run("""
globalThis.leak=1;
module.exports.getStreams=()=>{setTimeout(()=>fetch('https://late.test'), 50); return [];};
""");
    expect(
      (await run(
        "module.exports.getStreams=()=>[{url:'https://example.test',title:typeof leak}]",
      )).single.title,
      'undefined',
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(calls, isEmpty);
  });

  test('enforces the deadline for an unresolved promise', () async {
    runtime.dispose();
    runtime = NuvioRuntime(
      fetch: (r) async => echo(r),
      scrapeTimeout: const Duration(milliseconds: 200),
    );
    expect(
      await run(
        'module.exports.getStreams=()=>new Promise(()=>{})',
      ).timeout(const Duration(seconds: 3)),
      isEmpty,
    );
  });

  test('limits concurrent scrapes to four', () async {
    runtime.dispose();
    var active = 0;
    var peak = 0;
    runtime = NuvioRuntime(
      fetch: (req) async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(const Duration(milliseconds: 120));
        active--;
        return echo(req);
      },
    );
    await Future.wait(
      List.generate(
        6,
        (_) => run(
          "module.exports.getStreams=async()=>{await fetch('https://example.test'); return [];}",
        ),
      ),
    );
    expect(peak, 4);
  });

  test('cancels a scrape with a pending fetch', () async {
    runtime.dispose();
    final ready = Completer<void>();
    runtime = NuvioRuntime(
      fetch: (req) {
        ready.complete();
        return Completer<NuvioHttpResponse>().future;
      },
    );
    final cancel = CancelToken();
    final result = runtime.run(
      code: "module.exports.getStreams=()=>fetch('https://example.test')",
      scraperUid: 'test',
      query: movie,
      cancel: cancel,
    );
    await ready.future.timeout(const Duration(seconds: 3));
    cancel.cancel();
    expect(await result.timeout(const Duration(seconds: 1)), isEmpty);
  });

  test('times out a spinning worker while the caller keeps ticking', () async {
    JsEngine.debugRunsOffUiIsolateOverride = true;
    runtime.dispose();
    final started = Completer<void>();
    runtime = NuvioRuntime(
      scrapeTimeout: const Duration(seconds: 1),
      fetch: (request) async {
        started.complete();
        return echo(request);
      },
    );
    var ticks = 0;
    final timer = Timer.periodic(
      const Duration(milliseconds: 10),
      (_) => ticks++,
    );
    addTearDown(timer.cancel);
    final result = run("""
module.exports.getStreams=async()=>{
  await fetch('https://example.test');
  while(true){}
};
""");
    await started.future.timeout(const Duration(milliseconds: 900));
    final before = ticks;
    expect(await result.timeout(const Duration(seconds: 3)), isEmpty);
    expect(ticks - before, greaterThan(5));
  });
}
