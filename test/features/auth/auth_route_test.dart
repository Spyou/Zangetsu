import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:watch_app/core/environment.dart';
import 'package:watch_app/core/supabase/auth_route.dart';

String anonKey([String role = 'anon']) =>
    'header.${base64Url.encode(utf8.encode(jsonEncode({'role': role})))}.signature';

Map<String, dynamic> manifest({
  int generation = 1,
  String authority = 'vps',
  String? key,
}) => {
  'schema': 1,
  'generation': generation,
  'authority': authority,
  'anonKey': key ?? anonKey(),
};

class RejectingPreferences implements SharedPreferences {
  @override
  Object? get(String key) => null;

  @override
  Future<bool> setString(String key, String value) async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SharedPreferences prefs;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
  });

  AuthRouteResolver resolver(Map<String, dynamic>? data) => AuthRouteResolver(
    preferences: prefs,
    client: MockClient((request) async {
      expect(request.followRedirects, isFalse);
      expect(request.headers.containsKey('authorization'), isFalse);
      expect(request.url.host, 'sync.zangetsu.online');
      return http.Response(
        data == null ? '' : jsonEncode(data),
        data == null ? 404 : 200,
      );
    }),
  );

  test('missing manifest uses built-in VPS configuration', () async {
    final decision = await resolver(null).resolve();
    expect(decision.route.url, Environment.vpsAuthUrl);
    expect(decision.route.anonKey, Environment.vpsAuthAnonKey);
    expect(decision.changed, isFalse);
  });

  test(
    'legacy cached Cloud settings fall back to VPS without the manifest',
    () async {
      await prefs.setString(
        AuthRouteResolver.cacheKey,
        jsonEncode(manifest(generation: 1, authority: 'cloud')),
      );
      final decision = await resolver(null).resolve();
      expect(decision.route.url, Environment.vpsAuthUrl);
      expect(decision.route.anonKey, Environment.vpsAuthAnonKey);
      expect(decision.changed, isTrue);
    },
  );

  test('selects and caches VPS endpoint and public key together', () async {
    final decision = await resolver(manifest()).resolve();
    expect(decision.route.url, 'https://sb.zangetsu.online');
    expect(decision.route.anonKey, anonKey());
    expect(decision.changed, isTrue);
    expect(prefs.getString(AuthRouteResolver.cacheKey), isNotNull);
  });

  test(
    'cached VPS survives unavailable config without repeating transition',
    () async {
      await resolver(manifest()).resolve();
      final decision = await resolver(null).resolve();
      expect(decision.route.authority, 'vps');
      expect(decision.changed, isFalse);
    },
  );

  test('VPS never returns to Cloud even with a newer generation', () async {
    await resolver(manifest()).resolve();
    final decision = await resolver(
      manifest(generation: 2, authority: 'cloud'),
    ).resolve();
    expect(decision.route.authority, 'vps');
  });

  test(
    'stale or conflicting same-generation keys cannot replace cache',
    () async {
      await resolver(manifest(generation: 3)).resolve();
      for (final generation in [2, 3]) {
        final decision = await resolver(
          manifest(generation: generation, key: anonKey('other')),
        ).resolve();
        expect(decision.route.anonKey, anonKey());
        expect(decision.route.generation, 3);
      }
    },
  );

  test('only public anonymous keys are accepted', () async {
    for (final key in [
      anonKey('service_role'),
      'sb_secret_invalid',
      '',
      'invalid',
    ]) {
      final decision = await resolver(manifest(key: key)).resolve();
      expect(decision.route.authority, 'vps');
      expect(prefs.getString(AuthRouteResolver.cacheKey), isNull);
    }
  });

  test('rejects unknown authority, schema and invalid generation', () async {
    for (final data in [
      {...manifest(), 'authority': 'https://invalid.example'},
      {...manifest(), 'schema': 2},
      {...manifest(), 'schema': 1.0},
      {...manifest(), 'generation': -1},
      {...manifest(), 'generation': 1.5},
      {...manifest(), 'url': 'https://invalid.example'},
    ]) {
      final decision = await resolver(data).resolve();
      expect(decision.route.authority, 'vps');
    }
  });

  test('opaque publishable keys are accepted', () async {
    final decision = await resolver(
      manifest(key: 'sb_publishable_public-test-key'),
    ).resolve();
    expect(decision.route.authority, 'vps');
  });

  test('oversized and non-string caches use the built-in VPS route', () async {
    await prefs.setString(AuthRouteResolver.cacheKey, 'x' * 17000);
    expect((await resolver(null).resolve()).route, AuthRoute.vps);
    await prefs.setInt(AuthRouteResolver.cacheKey, 2);
    expect((await resolver(null).resolve()).route, AuthRoute.vps);
  });

  test('network exceptions preserve a migrated device', () async {
    await resolver(manifest()).resolve();
    final offline = AuthRouteResolver(
      preferences: prefs,
      client: MockClient((_) async => throw http.ClientException('offline')),
    );
    expect((await offline.resolve()).route.authority, 'vps');
  });

  test('timeout retains cache within the startup budget', () async {
    await resolver(manifest()).resolve();
    final slow = AuthRouteResolver(
      preferences: prefs,
      client: MockClient(
        (_) => Future<http.Response>.delayed(
          const Duration(milliseconds: 60),
          () => http.Response('', 500),
        ),
      ),
      timeout: const Duration(milliseconds: 1),
    );
    expect((await slow.resolve()).route.authority, 'vps');
  });

  test(
    'corrupted cache uses the built-in VPS route on outage or Cloud rollback',
    () async {
      await prefs.setString(AuthRouteResolver.cacheKey, '{broken');
      expect((await resolver(null).resolve()).route, AuthRoute.vps);
      expect(
        (await resolver(manifest(authority: 'cloud')).resolve()).route,
        AuthRoute.vps,
      );
    },
  );

  test(
    'fresh install survives a manifest timeout without touching stored session',
    () async {
      const saved = '{"user":{"id":"existing-user"}}';
      await prefs.setString(Environment.supabaseSessionStorageKey, saved);
      final slow = AuthRouteResolver(
        preferences: prefs,
        client: MockClient(
          (_) => Future<http.Response>.delayed(
            const Duration(milliseconds: 60),
            () => http.Response(jsonEncode(manifest()), 200),
          ),
        ),
        timeout: const Duration(milliseconds: 1),
      );
      final result = await slow.resolve();
      expect(result.route, AuthRoute.vps);
      expect(prefs.getString(Environment.supabaseSessionStorageKey), saved);
      expect(prefs.getString(AuthRouteResolver.cacheKey), isNull);
    },
  );

  test('failed manifest persistence keeps the built-in VPS route', () async {
    final decision = await AuthRouteResolver(
      preferences: RejectingPreferences(),
      client: MockClient(
        (_) async => http.Response(jsonEncode(manifest()), 200),
      ),
    ).resolve();
    expect(decision.route, AuthRoute.vps);
    expect(decision.changed, isFalse);
  });

  test('a corrupt HTTP 200 body cannot overwrite a known VPS key', () async {
    await resolver(manifest(generation: 3)).resolve();
    for (final bytes in [
      utf8.encode('{"authority":"vps"'),
      [0xff, 0xfe],
    ]) {
      final broken = AuthRouteResolver(
        preferences: prefs,
        client: MockClient((_) async => http.Response.bytes(bytes, 200)),
      );
      final decision = await broken.resolve();
      expect(decision.route.generation, 3);
      expect(decision.route.anonKey, anonKey());
    }
  });

  test('valid network settings repair corrupted cached settings', () async {
    await prefs.setString(AuthRouteResolver.cacheKey, '{broken');
    final decision = await resolver(manifest()).resolve();
    expect(decision.route.authority, 'vps');
  });

  test('redirect and oversized body do not change authority', () async {
    for (final response in [
      http.Response('', 302),
      http.Response('x' * 17000, 200),
    ]) {
      final result = await AuthRouteResolver(
        preferences: prefs,
        client: MockClient((_) async => response),
      ).resolve();
      expect(result.route.authority, 'vps');
    }
  });
}
