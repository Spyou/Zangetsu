import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/update/update_service.dart';

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('only Android updates itself', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(UpdateService.isSupported, isTrue);

    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(UpdateService.isSupported, isFalse);

    var asked = false;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            asked = true;
            handler.reject(DioException(requestOptions: options));
          },
        ),
      );
    expect(await UpdateService(dio: dio).checkForUpdate(), isNull);
    expect(asked, isFalse);
  });
}
