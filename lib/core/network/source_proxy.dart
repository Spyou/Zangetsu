import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:socks_socket/socks_connection.dart';

enum SourceProxyProtocol { http, socks5 }

class SourceProxyConfig {
  SourceProxyConfig({
    required this.protocol,
    required String host,
    required this.port,
    this.username = '',
    this.password = '',
  }) : host = host.trim().replaceFirstMapped(
         RegExp(r'^\[([^\]]+)\]$'),
         (match) => match[1]!,
       ) {
    if (port < 1 || port > 65535) {
      throw const FormatException('Enter a port between 1 and 65535.');
    }
    final address = InternetAddress.tryParse(this.host);
    if (address == null &&
        (this.host.length > 253 ||
            !RegExp(
              r'^[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)*\.?$',
            ).hasMatch(this.host))) {
      throw const FormatException('Enter a hostname or IP address.');
    }
    if (username.isEmpty != password.isEmpty ||
        username.contains(':') && protocol == SourceProxyProtocol.http ||
        utf8.encode(username).length > 255 ||
        utf8.encode(password).length > 255) {
      throw const FormatException(
        'Enter a valid username and password, or leave both blank.',
      );
    }
  }

  final SourceProxyProtocol protocol;
  final String host;
  final int port;
  final String username;
  final String password;

  String get endpoint => host.contains(':') ? '[$host]:$port' : '$host:$port';

  IOHttpClientAdapter createAdapter() =>
      IOHttpClientAdapter(createHttpClient: newHttpClient);

  HttpClient newHttpClient() {
    final client = HttpClient()..idleTimeout = const Duration(seconds: 3);
    if (protocol == SourceProxyProtocol.http) {
      client.findProxy = (_) => 'PROXY $endpoint';
      if (username.isNotEmpty) {
        client.authenticateProxy = (host, port, scheme, realm) async {
          if (scheme.toLowerCase() != 'basic' || realm == null) return false;
          client.addProxyCredentials(
            host,
            port,
            realm,
            HttpClientBasicCredentials(username, password),
          );
          return true;
        };
      }
    } else {
      final credentials = username.isEmpty
          ? null
          : SocksCredentials(username, password);
      client.findProxy = (_) => 'DIRECT';
      client.connectionFactory = (uri, _, _) async {
        const timeout = Duration(seconds: 8);
        final address =
            InternetAddress.tryParse(host) ??
            (await InternetAddress.lookup(host).timeout(timeout)).first;
        return SocksConnection.start(
          proxyHost: address,
          proxyPort: port,
          targetHost: uri.host,
          targetPort: uri.port,
          tlsHost: uri.scheme == 'https' ? uri.host : null,
          credentials: credentials,
          timeout: timeout,
        );
      };
    }
    return client;
  }

  Map<String, Object> _toJson() => {
    'protocol': protocol.name,
    'host': host,
    'port': port,
    'username': username,
    'password': password,
  };

  factory SourceProxyConfig._fromJson(Map<String, dynamic> json) =>
      SourceProxyConfig(
        protocol: SourceProxyProtocol.values.byName(json['protocol'] as String),
        host: json['host'] as String,
        port: json['port'] as int,
        username: json['username'] as String,
        password: json['password'] as String,
      );
}

class SourceProxy {
  SourceProxy([this._storage = const FlutterSecureStorage()]);

  static const _key = 'source_proxy_v1';
  final FlutterSecureStorage _storage;
  SourceProxyConfig? _config;
  SourceProxyConfig? get config => _config;

  Future<void> load() async {
    try {
      final raw = await _storage.read(key: _key);
      _config = raw == null
          ? null
          : SourceProxyConfig._fromJson(
              jsonDecode(raw) as Map<String, dynamic>,
            );
    } on Exception {
      // A stale or inaccessible secure-store entry must not prevent startup.
      _config = null;
    } on TypeError {
      _config = null;
    } on ArgumentError {
      _config = null;
    }
    await _pushToNative();
  }

  /// CloudStream, Aniyomi/Mihon and novel sources run natively; hand them the
  /// same proxy. Best-effort (no-op off Android / in tests).
  Future<void> _pushToNative() async {
    if (!Platform.isAndroid) return;
    final c = _config;
    try {
      await const MethodChannel('zangetsu/cloudstream').invokeMethod(
        'setSourceProxy',
        c == null
            ? <String, Object?>{}
            : {
                'socks': c.protocol == SourceProxyProtocol.socks5,
                'host': c.host,
                'port': c.port,
                'username': c.username,
                'password': c.password,
              },
      );
    } catch (_) {}
  }

  Future<void> save(SourceProxyConfig? config) async {
    if (config == null) {
      await _storage.delete(key: _key);
    } else {
      await _storage.write(key: _key, value: jsonEncode(config._toJson()));
    }
    _config = config;
    await _pushToNative();
  }

  HttpClientAdapter createAdapter() => _SourceProxyAdapter(this);

  /// Same proxy for code that speaks package:http (Stremio addons).
  http.Client createHttpClient() => _SourceProxyHttpClient(this);

  Future<Duration> test(SourceProxyConfig config) async {
    const timeout = Duration(seconds: 8);
    final dio = Dio(
      BaseOptions(connectTimeout: timeout, receiveTimeout: timeout),
    )..httpClientAdapter = config.createAdapter();
    final stopwatch = Stopwatch()..start();
    try {
      await dio.head<void>('https://example.com/').timeout(timeout);
      return stopwatch.elapsed;
    } finally {
      dio.close(force: true);
    }
  }
}

class _SourceProxyAdapter implements HttpClientAdapter {
  _SourceProxyAdapter(this.settings);

  final SourceProxy settings;
  SourceProxyConfig? _activeConfig;
  IOHttpClientAdapter _adapter = IOHttpClientAdapter();
  bool _closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    final config = settings.config;
    if (!_closed && !identical(config, _activeConfig)) {
      _adapter.close();
      _adapter = config?.createAdapter() ?? IOHttpClientAdapter();
      _activeConfig = config;
    }
    return _adapter.fetch(options, requestStream, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    _adapter.close(force: force);
  }
}

class _SourceProxyHttpClient extends http.BaseClient {
  _SourceProxyHttpClient(this.settings);

  final SourceProxy settings;
  SourceProxyConfig? _activeConfig;
  http.Client _inner = http.Client();
  bool _closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final config = settings.config;
    if (!_closed && !identical(config, _activeConfig)) {
      _inner.close();
      _inner = config == null
          ? http.Client()
          : IOClient(config.newHttpClient());
      _activeConfig = config;
    }
    return _inner.send(request);
  }

  @override
  void close() {
    _closed = true;
    _inner.close();
  }
}
