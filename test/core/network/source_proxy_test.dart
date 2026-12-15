import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:watch_app/core/network/source_proxy.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  HttpOverrides.global = null;
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('rejects proxy rules supplied as a hostname and invalid ports', () {
    for (final host in ['', 'localhost:123; DIRECT', 'https://proxy.local']) {
      expect(
        () => SourceProxyConfig(
          protocol: SourceProxyProtocol.http,
          host: host,
          port: 8080,
        ),
        throwsFormatException,
      );
    }
    for (final port in [0, 65536]) {
      expect(
        () => SourceProxyConfig(
          protocol: SourceProxyProtocol.socks5,
          host: 'localhost',
          port: port,
        ),
        throwsFormatException,
      );
    }
  });

  test('sets, persists and clears an authenticated HTTP proxy', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var directRequests = 0;
    origin.listen((request) {
      directRequests++;
      request.response.write('direct');
      unawaited(request.response.close());
    });
    addTearDown(() => origin.close(force: true));

    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final authorized = <Uri>[];
    proxy.listen((request) {
      if (request.headers.value(HttpHeaders.proxyAuthorizationHeader) ==
          'Basic ${base64Encode(utf8.encode('user:secret'))}') {
        authorized.add(request.uri);
        request.response.write('proxied');
      } else {
        request.response.statusCode = HttpStatus.proxyAuthenticationRequired;
        request.response.headers.set(
          HttpHeaders.proxyAuthenticateHeader,
          'Basic realm="test"',
        );
      }
      unawaited(request.response.close());
    });
    addTearDown(() => proxy.close(force: true));

    final settings = SourceProxy();
    final dio = Dio(BaseOptions(connectTimeout: const Duration(seconds: 2)))
      ..httpClientAdapter = settings.createAdapter();
    addTearDown(() => dio.close(force: true));
    final url = 'http://127.0.0.1:${origin.port}/source';
    expect((await dio.get<String>(url)).data, 'direct');

    await settings.save(
      SourceProxyConfig(
        protocol: SourceProxyProtocol.http,
        host: '127.0.0.1',
        port: proxy.port,
        username: 'user',
        password: 'secret',
      ),
    );
    expect((await dio.get<String>(url)).data, 'proxied');
    expect(authorized, [Uri.parse(url)]);
    expect(directRequests, 1);
    final restored = SourceProxy();
    await restored.load();
    expect(restored.config?.endpoint, '127.0.0.1:${proxy.port}');

    await proxy.close(force: true);
    await expectLater(dio.get<String>(url), throwsA(isA<DioException>()));
    expect(directRequests, 1);

    await settings.save(null);
    await restored.load();
    expect(restored.config, isNull);
    expect((await dio.get<String>(url)).data, 'direct');
  });

  test('SOCKS5 sends the destination hostname to the proxy', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    final seenHost = Completer<String>();
    server.listen((socket) async {
      final input = StreamIterator(socket);
      try {
        if (!await input.moveNext()) return;
        socket.add([5, 0]);
        await socket.flush();
        if (!await input.moveNext()) return;
        final command = input.current;
        seenHost.complete(ascii.decode(command.sublist(5, 5 + command[4])));
        socket.add([5, 0, 0, 1, 127, 0, 0, 1, 0, 80]);
        await socket.flush();
        if (!await input.moveNext()) return;
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\nproxy');
        await socket.flush();
      } catch (error, stack) {
        if (!seenHost.isCompleted) seenHost.completeError(error, stack);
      } finally {
        await input.cancel();
        socket.destroy();
      }
    });
    final settings = SourceProxy();
    await settings.save(
      SourceProxyConfig(
        protocol: SourceProxyProtocol.socks5,
        host: '127.0.0.1',
        port: server.port,
      ),
    );
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 2),
        receiveTimeout: const Duration(seconds: 2),
      ),
    )..httpClientAdapter = settings.createAdapter();
    addTearDown(() => dio.close(force: true));

    expect(
      (await dio.get<String>('http://source.invalid/video')).data,
      'proxy',
    );
    expect(await seenHost.future, 'source.invalid');
  });

  test('package:http client (Stremio addons) follows the proxy live', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    origin.listen((r) {
      r.response.write('direct');
      unawaited(r.response.close());
    });
    addTearDown(() => origin.close(force: true));
    final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    proxy.listen((r) {
      r.response.write('proxied');
      unawaited(r.response.close());
    });
    addTearDown(() => proxy.close(force: true));

    final settings = SourceProxy();
    final client = settings.createHttpClient();
    addTearDown(client.close);
    final url = Uri.parse('http://127.0.0.1:${origin.port}/x');
    expect(
      (await http.Response.fromStream(
        await client.send(http.Request('GET', url)),
      )).body,
      'direct',
    );

    await settings.save(
      SourceProxyConfig(
        protocol: SourceProxyProtocol.http,
        host: '127.0.0.1',
        port: proxy.port,
      ),
    );
    expect((await client.get(url)).body, 'proxied');

    await settings.save(null);
    expect((await client.get(url)).body, 'direct');
  });
}
