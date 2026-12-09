import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:get_it/get_it.dart';

import '../metadata/tmdb.dart';
import '../zmode/tmdb_catalogue.dart';
import '../zmode/zmode_ids.dart';
import 'nuvio_anime_mapping.dart';
import 'nuvio_manager.dart';
import 'nuvio_provider.dart';
import 'nuvio_runtime.dart';

Future<void> registerNuvioDependencies(
  GetIt services, {
  required NuvioManager manager,
  required Dio network,
  required Dio catalogue,
}) async {
  await manager.init();
  services.registerSingleton<NuvioManager>(
    manager,
    dispose: (instance) {
      instance.dispose();
      network.close(force: true);
    },
  );
  services.registerLazySingleton<NuvioRuntime>(
    () => NuvioRuntime(
      fetch: (request) => fetchNuvioHttp(network, request),
      concurrency: () => manager.maxConcurrentPlugins,
    ),
    dispose: (runtime) => runtime.dispose(),
  );
  services.registerLazySingleton<NuvioProvider>(() {
    final tmdb = TmdbCatalogue(TmdbCatalogue.dioGet(catalogue));
    return NuvioProvider(
      manager: services<NuvioManager>(),
      runtime: services<NuvioRuntime>(),
      tvEpisodes: (id) async =>
          (await tmdb.detail(ZCanonical(ZKind.tv, 'tmdb:$id'))).episodes,
      animeLookup: nuvioAnimeLookup(catalogue),
      tmdbApiKey: () => Tmdb.apiKey,
    );
  });
}

void refreshNuvioAfterBoot(NuvioManager manager) {
  unawaited(Future<void>.sync(manager.refreshDue).catchError((Object _) {}));
}

Future<NuvioHttpResponse> fetchNuvioHttp(
  Dio dio,
  NuvioHttpRequest request,
) async {
  final uri = Uri.tryParse(request.url);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    throw const FormatException('Invalid plugin HTTP URL.');
  }
  const limit = 2 * 1024 * 1024;
  final encoded = request.bodyBase64;
  if (encoded != null && encoded.length > ((limit + 2) ~/ 3) * 4) {
    throw const FormatException('Plugin request exceeds 2 MiB.');
  }
  final body = encoded == null ? null : base64Decode(encoded);
  if ((body?.length ?? 0) > limit) {
    throw const FormatException('Plugin request exceeds 2 MiB.');
  }
  final response = await dio.requestUri<ResponseBody>(
    uri,
    data: body ?? request.body,
    cancelToken: request.cancelToken,
    options: Options(
      method: request.method,
      headers: request.headers,
      followRedirects: request.followRedirects,
      responseType: ResponseType.stream,
      validateStatus: (status) => status != null,
    ),
  );
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in response.data!.stream) {
    if (bytes.length + chunk.length > limit) {
      throw const FormatException('Plugin response exceeds 2 MiB.');
    }
    bytes.add(chunk);
  }
  final data = bytes.takeBytes();
  return NuvioHttpResponse(
    status: response.statusCode!,
    statusText: response.statusMessage ?? '',
    url: response.realUri.toString(),
    body: utf8.decode(data, allowMalformed: true),
    bodyBase64: base64Encode(data),
    headers: response.headers.map.map(
      (key, values) => MapEntry(key, values.join(', ')),
    ),
  );
}
