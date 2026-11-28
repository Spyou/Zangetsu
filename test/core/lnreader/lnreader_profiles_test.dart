import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/lnreader/lnreader_extension_service.dart';
import 'package:watch_app/core/lnreader/lnreader_manager.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';

/// LNReader per profile: the plugin JS is stored once, each profile owns its
/// own list, and the plugin is only deleted with its last owner.
const _js = '''
module.exports.default = {
  name: 'P', site: 'https://p.test/', version: '1.0.0', filters: {},
  popularNovels: function (p, o) { return Promise.resolve([]); },
  searchNovels: function (t, p) { return Promise.resolve([]); },
  parseNovel: function (x) { return Promise.resolve({name: 'N', chapters: []}); },
  parseChapter: function (x) { return Promise.resolve(''); },
};
''';

LnReaderPluginMeta _meta(String id) => LnReaderPluginMeta(
  id: id,
  name: 'Plugin $id',
  site: 'https://$id.test/',
  lang: 'en',
  version: '1.0.0',
  url: 'https://cdn.test/$id.js',
  iconUrl: '',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;
  late LnReaderManager manager;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lnr-profiles');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
    manager = LnReaderManager(
      profiles: sources,
      service: LnReaderExtensionService(httpGet: (url) async => _js),
      fetch: (url, init) async => throw StateError('no fetch expected'),
    );
    await manager.init();
  });

  tearDown(() async {
    await Hive.deleteFromDisk();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  List<String> ids() =>
      manager.installedMetas().map((m) => m.id).toList()..sort();

  test(
    'a plugin installed before profiles belongs to the main profile',
    () async {
      await manager.service.install(_meta('a')); // as an old install would be
      expect(ids(), ['a']);
      active = 'p2'; // on primary by default
      expect(ids(), ['a']);
    },
  );

  test('a profile with its own list sees only what it installs', () async {
    await sources.setUsesPrimary('p2', false);
    await manager.service.install(_meta('old'));
    active = 'p2';
    expect(ids(), isEmpty);
    await manager.install(_meta('new'));
    expect(ids(), ['new']);
    expect(manager.installedSources.map((s) => s.id), ['lnr:new']);
    active = kDefaultProfileId;
    expect(ids(), [
      'old',
    ], reason: 'p2 install must not reach the main profile');
  });

  test('installing what another profile has needs no download', () async {
    await manager.install(_meta('a')); // main profile
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await manager.install(_meta('a')); // already on the device
    expect(ids(), ['a']);
  });

  test('the plugin goes only with its last owner', () async {
    await manager.install(_meta('a'));
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await manager.install(_meta('a'));
    await manager.uninstall('a'); // p2 leaves
    expect(ids(), isEmpty);
    expect(manager.metaFor('a'), isNotNull, reason: 'still on the device');
    active = kDefaultProfileId;
    expect(ids(), ['a']);
    await manager.uninstall('a'); // last owner
    expect(manager.metaFor('a'), isNull);
  });

  test('a profile on the main list cannot install or remove', () async {
    await manager.install(_meta('a'));
    active = 'p3'; // uses primary
    expect(
      () => manager.install(_meta('b')),
      throwsA(isA<SourcesLockedException>()),
    );
    expect(
      () => manager.uninstall('a'),
      throwsA(isA<SourcesLockedException>()),
    );
    active = kDefaultProfileId;
    expect(ids(), ['a']);
  });
}
