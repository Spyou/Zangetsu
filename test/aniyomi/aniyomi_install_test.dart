import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_extension_service.dart';
import 'package:watch_app/core/aniyomi/aniyomi_provider.dart';
import 'package:watch_app/core/aniyomi/aniyomi_repo.dart';
import 'package:watch_app/core/hive/source_origin_store.dart';
import 'package:watch_app/core/provider/provider_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AniyomiManager manager;

  const channel = MethodChannel('zangetsu/aniyomi');

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('aniyomi_install_test_');
    manager = AniyomiManager();

    // Initialise Hive with the temp dir so box open/write doesn't touch the
    // real device storage and is cleaned up after each test.
    Hive.init(tempDir.path);
    await Hive.openBox<dynamic>(AniyomiExtensionService.installedBoxName);

    // Mock the native channel: installExtension is a no-op; listSources
    // returns one source from the 'com.test.anime' package.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'installExtension':
          return null; // void
        case 'listSources':
          return jsonEncode([
            {
              'id': 42,
              'name': 'TestAnime',
              'lang': 'en',
              'nsfw': false,
              'pkg': 'com.test.anime',
              'baseUrl': 'https://test.anime.example.com',
            }
          ]);
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  // ---------------------------------------------------------------------------
  // Happy path: install succeeds → providers with ani: prefix are returned and
  // registered in the AniyomiManager.
  // ---------------------------------------------------------------------------
  test(
      'installFromRepo returns providers whose ids start with ani: '
      'and registers them in the manager', () async {
    final entry = AniyomiRepoEntry(
      name: 'TestAnime',
      pkg: 'com.test.anime',
      apk: 'test-v1.0.apk',
      lang: 'en',
      version: '1.0',
      code: 1,
      nsfw: false,
      sources: [],
      repoBaseUrl: 'https://repo.example.com',
    );

    final service = AniyomiExtensionService();
    final providers = await service.installFromRepo(
      entry,
      // Write a dummy APK file instead of doing a real network request.
      downloader: (url, path) async {
        await File(path).writeAsBytes([]);
      },
      apkDirectory: tempDir,
      manager: manager,
    );

    // All returned providers must have the ani: prefix.
    expect(providers, isNotEmpty);
    expect(providers.every((p) => p.sourceId.startsWith('ani:')), isTrue,
        reason: 'every provider id must start with ani:');

    // The manager must have been populated with the same providers.
    expect(manager.all, isNotEmpty);
    expect(manager.all.every((p) => p.sourceId.startsWith('ani:')), isTrue,
        reason: 'every registered provider id must start with ani:');

    // Sanity-check the concrete values from our mocked listSources reply.
    expect(providers.first.sourceId, 'ani:42');
    expect(providers.first.displayName, 'TestAnime');
  });

  // ---------------------------------------------------------------------------
  // Failure path: a download error must yield [] and must NOT throw.
  // ---------------------------------------------------------------------------
  test('installFromRepo returns [] and does not throw when download fails',
      () async {
    final entry = AniyomiRepoEntry(
      name: 'TestAnime',
      pkg: 'com.test.anime',
      apk: 'test-v1.0.apk',
      lang: 'en',
      version: '1.0',
      code: 1,
      nsfw: false,
      sources: [],
      repoBaseUrl: 'https://repo.example.com',
    );

    final service = AniyomiExtensionService();

    // Downloader that always throws to simulate a network error.
    Future<List<Object?>> call() => service.installFromRepo(
          entry,
          downloader: (url, path) async {
            throw const SocketException('connection refused');
          },
          apkDirectory: tempDir,
          manager: manager,
        );

    // Must not throw — await directly; any exception would fail the test.
    final result = await call();
    expect(result, isEmpty);

    // Manager must remain empty after a failed install.
    expect(manager.all, isEmpty);
  });

  // ---------------------------------------------------------------------------
  // Updates: whatever goes wrong, the version that worked stays.
  // ---------------------------------------------------------------------------
  group('a failed update keeps the installed version', () {
    late File apk;

    setUp(() async {
      apk = File('${tempDir.path}/com.test.anime.apk');
      await apk.writeAsString('old');
      await Hive.box<dynamic>(
        AniyomiExtensionService.installedBoxName,
      ).put('com.test.anime', apk.path);
    });

    AniyomiRepoEntry entry() => AniyomiRepoEntry(
          name: 'TestAnime',
          pkg: 'com.test.anime',
          apk: 'test-v2.0.apk',
          lang: 'en',
          version: '2.0',
          code: 2,
          nsfw: false,
          sources: [],
          repoBaseUrl: 'https://repo.example.com/index.min.json',
        );

    Future<List<Object?>> update(
      Future<void> Function(String url, String path) downloader,
    ) =>
        AniyomiExtensionService().installFromRepo(
          entry(),
          downloader: downloader,
          apkDirectory: tempDir,
          manager: manager,
          claim: false,
        );

    test('when the download breaks off', () async {
      final result = await update((_, path) async {
        await File(path).writeAsString('half');
        throw const SocketException('connection lost');
      });
      expect(result, isEmpty);
      expect(await apk.readAsString(), 'old');
      expect(File('${apk.path}.part').existsSync(), isFalse);
    });

    test('when the new version will not load', () async {
      final loaded = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method != 'installExtension') return null;
        loaded.add(await apk.readAsString());
        if (loaded.last == 'new') throw PlatformException(code: 'LOAD');
        return null;
      });
      final result = await update((_, path) => File(path).writeAsString('new'));
      expect(result, isEmpty);
      expect(loaded, ['new', 'old']);
      expect(await apk.readAsString(), 'old');
    });

    test('two at once share one download, and dropped sources go', () async {
      manager.register(AniyomiProvider(
        info: const AniyomiSourceInfo(
          id: 7,
          name: 'Dropped',
          lang: 'en',
          baseUrl: '',
          pkg: 'com.test.anime',
          nsfw: false,
          version: '1.0',
          versionCode: 1,
        ),
      ));
      var downloads = 0;
      Future<void> download(String _, String path) async {
        downloads++;
        await Future<void>.delayed(const Duration(milliseconds: 20));
        await File(path).writeAsString('new');
      }

      final both = await Future.wait([update(download), update(download)]);
      expect(both, everyElement(isNotEmpty));
      expect(downloads, 1);
      expect(manager.all.map((p) => p.sourceId), ['ani:42']);
    });

    test('and a good one replaces it and remembers its repo', () async {
      await Hive.openBox<String>(SourceOriginStore.boxName);
      final result = await update((_, path) => File(path).writeAsString('new'));
      expect(result, isNotEmpty);
      expect(await apk.readAsString(), 'new');
      expect(File('${apk.path}.old').existsSync(), isFalse);
      expect(
        SourceOriginStore.repoFor('com.test.anime'),
        'https://repo.example.com',
      );
    });
  });
}
