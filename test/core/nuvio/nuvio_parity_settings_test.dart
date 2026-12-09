import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/core/nuvio/nuvio_script_store.dart';
import 'package:watch_app/features/sources/manage_source_route.dart';
import 'package:watch_app/features/sources/nuvio_sources_screen.dart';
import 'package:watch_app/features/sources/source_picker_row_actions.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _OrderManager extends NuvioManager {
  _OrderManager() : super(dio: Dio());

  @override
  List<NuvioScraper> targetScrapersFor(String type, String sourceId) => [
    for (final id in ['one', 'two', 'three'])
      NuvioScraper(
        uid: id,
        repoUrl: '',
        id: id,
        name: id,
        version: '1',
        filename: '$id.js',
        supportedTypes: const ['movie', 'series'],
        enabled: true,
        manifestEnabled: true,
        hasSettings: false,
      ),
  ];

  @override
  Future<String?> scriptOf(String uid) async => uid;
}

class _Runtime extends NuvioRuntime {
  _Runtime() : super(fetch: (_) async => throw StateError('no fetch'));

  final delivering = <String, Duration>{};

  @override
  Future<List<NuvioStream>> run({
    required String code,
    required String scraperUid,
    required NuvioQuery query,
    List<String> declaredTypes = const [],
    Map<String, dynamic> settings = const {},
    String? tmdbApiKey,
    CancelToken? cancel,
  }) async {
    final wait = delivering[scraperUid];
    if (wait == null) return [];
    await Future<void>.delayed(wait);
    return [NuvioStream(url: 'https://v.test/$scraperUid.mp4', title: 'x')];
  }
}

void main() {
  group('settings', () {
    late Directory dir;
    late NuvioManager manager;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('nuvio_parity_');
      Hive.init(dir.path);
      manager = NuvioManager(
        dio: Dio(),
        scripts: NuvioScriptStore(directoryProvider: () async => dir),
      );
      await manager.init();
    });

    tearDown(() async {
      await Hive.close();
      await dir.delete(recursive: true);
    });

    test('defaults match the reference: group off, Stremio off, 3 plugins', () {
      expect(manager.groupByRepo, isFalse);
      expect(manager.enableInStremioMode, isFalse);
      expect(manager.maxConcurrentPlugins, 3);
    });

    test('concurrency is clamped to 1..10', () async {
      await manager.setMaxConcurrentPlugins(0);
      expect(manager.maxConcurrentPlugins, 1);
      await manager.setMaxConcurrentPlugins(99);
      expect(manager.maxConcurrentPlugins, 10);
      await manager.setMaxConcurrentPlugins(6);
      expect(manager.maxConcurrentPlugins, 6);
    });

    test(
      'settings bump the revision and survive a backup round trip',
      () async {
        final before = manager.revision;
        await manager.setGroupByRepo(true);
        await manager.setEnableInStremioMode(true);
        await manager.setMaxConcurrentPlugins(7);
        expect(manager.revision, isNot(before));
        final exported = manager.exportBackup();
        expect(exported['groupByRepo'], true);
        expect(exported['enableInStremioMode'], true);
        expect(exported['maxConcurrentPlugins'], 7);

        await manager.setGroupByRepo(false);
        await manager.setEnableInStremioMode(false);
        await manager.setMaxConcurrentPlugins(2);
        await manager.restoreBackup({...exported, 'maxConcurrentPlugins': 500});
        expect(manager.groupByRepo, isTrue);
        expect(manager.enableInStremioMode, isTrue);
        expect(manager.maxConcurrentPlugins, 10);
      },
    );

    test('runtime accepts 1..10 and rejects the rest', () {
      for (final n in [1, 10]) {
        NuvioRuntime(
          fetch: (_) async => throw StateError('x'),
          maxConcurrent: n,
        );
      }
      for (final n in [0, 11]) {
        expect(
          () => NuvioRuntime(
            fetch: (_) async => throw StateError('x'),
            maxConcurrent: n,
          ),
          throwsRangeError,
        );
      }
    });
  });

  group('order by recent success', () {
    late _Runtime runtime;
    late NuvioProvider provider;

    setUp(() {
      runtime = _Runtime();
      provider = NuvioProvider(
        manager: _OrderManager(),
        runtime: runtime,
        tvEpisodes: (_) async => <Episode>[],
      );
    });

    List<String> order() => [
      for (final s in provider.orderScrapers(
        _OrderManager().targetScrapersFor('movie', nuvioSourceId),
      ))
        s.uid,
    ];

    test('manifest order when nothing has succeeded', () {
      expect(order(), ['one', 'two', 'three']);
    });

    test('recent successes go first, fastest first', () async {
      runtime.delivering['three'] = const Duration(milliseconds: 1);
      runtime.delivering['two'] = const Duration(milliseconds: 60);
      await provider.getVideoSources(NuvioProvider.movieRef('42'));
      expect(order(), ['three', 'two', 'one']);
    });
  });

  group('manage action', () {
    test('every Nuvio id opens the Nuvio screen', () {
      for (final id in [
        nuvioSourceId,
        nuvioScraperSourceId('s'),
        nuvioRepoSourceId('https://r.test/manifest.json'),
      ]) {
        expect(
          manageSourceScreenFor(id),
          isA<NuvioSourcesScreen>(),
          reason: id,
        );
      }
    });

    testWidgets('a Nuvio row shows one manage button and no solve action', (
      tester,
    ) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SourcePickerRowActions(sourceId: 'nuvio')),
        ),
      );
      expect(find.byIcon(Icons.tune_rounded), findsOneWidget);
      expect(find.byIcon(Icons.shield_rounded), findsNothing);
    });
  });
}
