import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/core/nuvio/nuvio_bootstrap.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());

  bool ready = false;
  int refreshes = 0;

  @override
  Future<void> init() async {
    await Future<void>.delayed(Duration.zero);
    ready = true;
  }

  @override
  Future<void> refreshDue() async {
    refreshes++;
    throw StateError('Refresh failure');
  }
}

class _BytesAdapter implements HttpClientAdapter {
  int length = 3;
  RequestOptions? request;
  List<int>? body;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    request = options;
    body = await requestStream?.expand((bytes) => bytes).toList();
    final bytes = Uint8List(length);
    bytes[0] = 255;
    return ResponseBody.fromBytes(bytes, 200, statusMessage: 'OK');
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('boot awaits the manager and leaves existing services intact', () async {
    final services = GetIt.asNewInstance();
    addTearDown(services.reset);
    final existing = Dio();
    services.registerSingleton<Dio>(existing);
    final manager = _Manager();
    await registerNuvioDependencies(
      services,
      manager: manager,
      network: Dio(),
      catalogue: existing,
    );
    expect(manager.ready, isTrue);
    expect(manager.hasEnabledScrapers, isFalse);
    expect(services<Dio>(), same(existing));
    expect(services<NuvioManager>(), same(manager));
    expect(services<NuvioProvider>().sourceId, 'nuvio');
    expect(services<NuvioRuntime>(), isA<NuvioRuntime>());

    refreshNuvioAfterBoot(manager);
    await Future<void>.delayed(Duration.zero);
    expect(manager.refreshes, 1);
  });

  test(
    'plain HTTP bridge preserves bytes and rejects oversized replies',
    () async {
      final adapter = _BytesAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(() => dio.close());
      const request = NuvioHttpRequest(
        url: 'https://example.test/data',
        method: 'POST',
        bodyBase64: '/wAB',
        followRedirects: false,
      );
      final response = await fetchNuvioHttp(dio, request);
      expect(response.bodyBase64, '/wAA');
      expect(response.statusText, 'OK');
      expect(adapter.body, [255, 0, 1]);
      expect(adapter.request?.followRedirects, isFalse);
      adapter.length = 2 * 1024 * 1024 + 1;
      await expectLater(
        fetchNuvioHttp(dio, request),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        fetchNuvioHttp(dio, const NuvioHttpRequest(url: 'file:///unexpected')),
        throwsA(isA<FormatException>()),
      );
    },
  );
}
