import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/error/exceptions.dart';
import 'package:watch_app/core/provider/js_engine.dart';
import 'package:watch_app/core/provider/provider_manager.dart';

/// Provider calls run on a small pool of engines instead of one. Under
/// `flutter test` the engines are in-process; the isolate path is checked on a
/// phone. What matters here is the routing: every engine knows every source, a
/// reply goes back to the engine that asked, and a dead engine fails its own
/// slot instead of spilling onto another.
class _StubAdapter implements HttpClientAdapter {
  _StubAdapter(this.bodies);
  final Map<String, String> bodies;
  int hits = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    hits++;
    await Future<void>.delayed(const Duration(milliseconds: 150));
    return ResponseBody.fromString(
      bodies[options.uri.toString()] ?? 'none',
      200,
      headers: {
        Headers.contentTypeHeader: ['text/plain'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// An engine that never boots.
class _DeadEngine implements JsEngine {
  @override
  Future<void> get ready => Future<void>.error(StateError('boot failed'));
  @override
  void post(String js) {}
  @override
  Future<JsResult> eval(String js) async =>
      const JsResult('dead', isError: true);
  @override
  Future<JsResult> callAsync(String js, Duration timeout) async =>
      const JsResult('dead', isError: true);
  @override
  void dispose() {}
}

const _slowEcho = '''
function search(x) {
  return new Promise(function(res) { setTimeout(function() { res(x); }, 400); });
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderManager manager;
  late _StubAdapter stub;

  ProviderManager build({
    JsEngine Function(int, JsChannelSink)? engineFactory,
  }) {
    final dio = Dio()..httpClientAdapter = stub;
    return manager = ProviderManager(
      dio: dio,
      jsPoolSize: 2,
      engineFactory: engineFactory,
    );
  }

  setUp(() {
    stub = _StubAdapter({});
    // Two in-process runtimes share flutter_js's channel registrations and
    // stall each other, so the pool tests run the Android shape: one isolate
    // per engine.
    JsEngine.debugRunsOffUiIsolateOverride = true;
  });
  tearDown(() {
    manager.disposeAll();
    JsEngine.debugRunsOffUiIsolateOverride = null;
  });

  test('two calls to different sources overlap', () async {
    build();
    await manager.load(sourceId: 'a', jsSource: _slowEcho);
    await manager.load(sourceId: 'b', jsSource: _slowEcho);

    final sw = Stopwatch()..start();
    final r = await Future.wait([
      manager.debugCall('a', 'search', ['one']),
      manager.debugCall('b', 'search', ['two']),
    ]);
    sw.stop();

    expect(r, ['"one"', '"two"']);
    // Serial would be ~800ms. Allow slack for a slow CI box, but well under.
    expect(sw.elapsedMilliseconds, lessThan(700));
  });

  test("a call's fetch reply goes back to the engine that asked", () async {
    stub = _StubAdapter({
      'https://stub.test/a': 'AAA',
      'https://stub.test/b': 'BBB',
    });
    build();
    String src(String url) =>
        '''
      async function search() { var r = await fetch('$url'); return await r.text(); }
    ''';
    await manager.load(sourceId: 'a', jsSource: src('https://stub.test/a'));
    await manager.load(sourceId: 'b', jsSource: src('https://stub.test/b'));

    final r = await Future.wait([
      manager.debugCall('a', 'search', const []),
      manager.debugCall('b', 'search', const []),
    ]);
    expect(r, ['"AAA"', '"BBB"']);
  });

  test(
    'identical in-flight fetches from two engines each resolve on their own',
    () async {
      stub = _StubAdapter({'https://stub.test/same': 'SHARED'});
      build();
      const js = '''
      async function search() { var r = await fetch('https://stub.test/same'); return await r.text(); }
    ''';
      await manager.load(sourceId: 'a', jsSource: js);
      await manager.load(sourceId: 'b', jsSource: js);

      final r = await Future.wait([
        manager.debugCall('a', 'search', const []),
        manager.debugCall('b', 'search', const []),
      ]);
      expect(r, ['"SHARED"', '"SHARED"']);
      expect(
        stub.hits,
        1,
        reason: 'the dedupe still shares one request on the wire',
      );
    },
  );

  test(
    'the same source called twice at once returns two correct results',
    () async {
      build();
      await manager.load(sourceId: 'a', jsSource: _slowEcho);
      final r = await Future.wait([
        manager.debugCall('a', 'search', ['x']),
        manager.debugCall('a', 'search', ['y']),
      ]);
      expect(r, ['"x"', '"y"']);
    },
  );

  test('settings and removal reach every engine', () async {
    build();
    await manager.load(
      sourceId: 'a',
      jsSource: '''
      function search() {
        return new Promise(function(res) {
          setTimeout(function() { res((__settings[__SOURCE_ID] || {}).n); }, 200);
        });
      }
    ''',
    );
    manager.setSettings('a', {'n': 'new'});
    await Future<void>.delayed(const Duration(milliseconds: 50));

    // Two overlapping calls land on both slots.
    final both = await Future.wait([
      manager.debugCall('a', 'search', const []),
      manager.debugCall('a', 'search', const []),
    ]);
    expect(both, ['"new"', '"new"']);

    manager.remove('a');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (final f in [
      manager.debugCall('a', 'search', const []),
      manager.debugCall('a', 'search', const []),
    ]) {
      await expectLater(f, throwsA(isA<JsRuntimeException>()));
    }
  });

  test(
    'an engine that failed to boot fails its own slot and never spills onto slot 0',
    () async {
      build(
        engineFactory: (i, sink) =>
            i == 1 ? _DeadEngine() : JsEngine(onChannel: sink),
      );
      // Loading still works: engine 0 is fine, the dead extra is dropped.
      await manager.load(sourceId: 'a', jsSource: _slowEcho);

      final results = await Future.wait([
        manager
            .debugCall('a', 'search', ['x'])
            .then<Object>((v) => v, onError: (Object e) => e),
        manager
            .debugCall('a', 'search', ['y'])
            .then<Object>((v) => v, onError: (Object e) => e),
      ]);
      final ok = results.whereType<String>().toList();
      final failed = results.whereType<JsRuntimeException>().toList();
      expect(ok, hasLength(1));
      expect(failed, hasLength(1));
      expect(failed.single.message, contains('unavailable'));
    },
  );
}
