import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/provider/provider_downloader.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';

/// Hostile cases for per-profile sources: races, odd profiles, deleted
/// profiles, a locked profile reaching for the registry directly, and a big
/// list. Each of these was a real bug or a plausible one.
void main() {
  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;
  const js = ProfileSources.nsJs;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('profile-sources-adv');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    await Hive.openBox<Map>(ProviderRegistry.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('many installs at once all keep their owner (no lost update)', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    // Two Install taps in a row used to read the same old record and the second
    // write erased the first.
    await Future.wait([
      for (var i = 0; i < 25; i++)
        sources.addOwner(js, 'r::s$i', alreadyOnDevice: false),
    ]);
    for (var i = 0; i < 25; i++) {
      expect(sources.isVisible(js, 'r::s$i'), isTrue, reason: 's$i lost');
    }
    active = kDefaultProfileId;
    expect(sources.isVisible(js, 'r::s0'), isFalse);
  });

  test('add and remove racing leave a consistent record', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await Future.wait([
      sources.addOwner(js, 'r::a', alreadyOnDevice: false),
      sources.removeOwner(js, 'r::a'),
      sources.addOwner(js, 'r::b', alreadyOnDevice: false),
    ]);
    expect(sources.isVisible(js, 'r::b'), isTrue);
    expect(sources.isVisible(js, 'r::a'), isFalse);
  });

  test('the signed-out guest profile manages the main list and is never '
      'locked', () async {
    active = kGuestProfileId;
    expect(sources.isLocked, isFalse);
    expect(sources.effective(), kDefaultProfileId);
    await sources.addOwner(js, 'r::g', alreadyOnDevice: false);
    active = kDefaultProfileId;
    expect(sources.isVisible(js, 'r::g'), isTrue);
  });

  test(
    'a profile cannot take a source it never had off someone else',
    () async {
      await sources.setUsesPrimary('p2', false);
      active = 'p2'; // own list, never owned r::a (the main profile's)
      expect(
        await sources.removeOwner(js, 'r::a'),
        isFalse,
        reason: 'file stays',
      );
      active = kDefaultProfileId;
      expect(sources.isVisible(js, 'r::a'), isTrue);
    },
  );

  test('switching to primary and back keeps the profile\'s own list', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await sources.addOwner(js, 'r::mine', alreadyOnDevice: false);
    await sources.setUsesPrimary('p2', true);
    expect(sources.isVisible(js, 'r::mine'), isFalse, reason: 'on primary now');
    await sources.setUsesPrimary('p2', false);
    expect(sources.isVisible(js, 'r::mine'), isTrue, reason: 'list came back');
  });

  test('a deleted profile\'s private source is not lost, it falls to the main '
      'profile', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await sources.addOwner(js, 'r::private', alreadyOnDevice: false);
    await sources.forgetProfile('p2');
    active = kDefaultProfileId;
    // Visible (and removable) rather than hidden junk taking up space.
    expect(sources.isVisible(js, 'r::private'), isTrue);
    expect(await sources.removeOwner(js, 'r::private'), isTrue);
  });

  test(
    'a corrupt record reads as "main profile\'s", never empty or a crash',
    () async {
      await Hive.box<dynamic>(
        ProfileSources.boxName,
      ).put('owners:js', 'garbage');
      expect(sources.isVisible(js, 'r::any'), isTrue);
      await Hive.box<dynamic>(ProfileSources.boxName).put('off:js', 42);
      expect(sources.isOff(js, 'r::any'), isFalse);
    },
  );

  test('a locked profile cannot change the registry directly', () async {
    final registry = ProviderRegistry(
      downloader: _Fetcher(),
      manager: _Loader(),
      profiles: sources,
    );
    await registry.install(sourceId: 'a', fileUrl: 'u', repoUrl: 'repo');
    active = 'p3'; // uses primary
    await expectLater(
      registry.install(sourceId: 'b', fileUrl: 'u', repoUrl: 'repo'),
      throwsA(isA<SourcesLockedException>()),
    );
    await registry.uninstall('repo::a'); // ignored
    await registry.setEnabled('repo::a', false); // ignored
    active = kDefaultProfileId;
    expect(registry.getAll().single.name, 'a');
    expect(registry.getAll().single.enabled, isTrue);
    expect(registry.getAllInstalled(), hasLength(1));
  });

  test('an update (claim: false) by a locked profile does not claim', () async {
    final registry = ProviderRegistry(
      downloader: _Fetcher(),
      manager: _Loader(),
      profiles: sources,
    );
    await registry.install(sourceId: 'a', fileUrl: 'u', repoUrl: 'repo');
    active = 'p3'; // uses primary: may refresh the shared file
    await registry.install(
      sourceId: 'a',
      fileUrl: 'u2',
      repoUrl: 'repo',
      claim: false,
    );
    expect(sources.owners(js, 'repo::a'), [kDefaultProfileId]);
  });

  test('a long list stays fast to filter', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    for (var i = 0; i < 400; i++) {
      await sources.addOwner(js, 'r::s$i', alreadyOnDevice: false);
    }
    final sw = Stopwatch()..start();
    var hits = 0;
    for (var round = 0; round < 10; round++) {
      for (var i = 0; i < 400; i++) {
        if (sources.isVisible(js, 'r::s$i') && !sources.isOff(js, 'r::s$i')) {
          hits++;
        }
      }
    }
    sw.stop();
    expect(hits, 4000);
    // 4000 lookups used to re-parse the whole record each time (~1.6M copies).
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });
}

class _Fetcher implements ProviderJsFetcher {
  @override
  Future<CachedProvider> fetch({
    required String name,
    required String url,
    bool force = false,
  }) async => CachedProvider(
    name: name,
    jsCode: '',
    url: url,
    fetchedAt: DateTime.now(),
  );
  @override
  Future<void> remove(String name) async {}
}

class _Loader implements ProviderRuntimeLoader {
  @override
  JsProvider? get(String id) => null;
  @override
  Future<void> load({
    required String sourceId,
    required String jsSource,
    String originRepoUrl = '',
    String displayName = '',
  }) async {}
  @override
  void setSettings(String sourceId, Map<String, dynamic> settings) {}
  @override
  void remove(String id) {}
}
