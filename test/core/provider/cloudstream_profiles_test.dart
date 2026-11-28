import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';

/// CloudStream per profile: plugin files are installed once, each profile has
/// its own view and its own on/off switches.
void main() {
  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;
  late CloudStreamManager cs;

  Map<String, dynamic> api(String name, String plugin) => {
    'name': name,
    'lang': 'en',
    'hasMainPage': true,
    'types': ['Movie'],
    'sourcePlugin': plugin,
    'mainUrl': 'https://$name.example',
  };

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('cs-profiles');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
    cs = CloudStreamManager(profiles: sources);
    cs.rebuildFromForTest([api('A', 'A@3@tagx'), api('B', 'B@1@tagx')]);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  List<String> names() => cs.enabled.map((p) => p.name).toList()..sort();

  test('plugins installed before profiles belong to the main profile', () {
    expect(names(), ['A', 'B']);
    active = 'p2'; // uses primary: same list
    expect(names(), ['A', 'B']);
  });

  test('a profile with its own list sees only what it owns', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    expect(names(), isEmpty, reason: 'nothing copied yet');
    await sources.addOwner(
      ProfileSources.nsCs,
      CloudStreamManager.pluginKey('A@3@tagx'),
      alreadyOnDevice: true,
    );
    expect(names(), ['A']);
    active = kDefaultProfileId;
    expect(names(), ['A', 'B']);
  });

  test('the owner key ignores the version, so an update keeps its owners', () {
    expect(
      CloudStreamManager.pluginKey('A@3@tagx'),
      CloudStreamManager.pluginKey('A@4@tagx'),
    );
    expect(CloudStreamManager.pluginKey('Legacy@2'), 'Legacy');
  });

  test('switching a source off is per profile', () async {
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    for (final key in ['A@tagx', 'B@tagx']) {
      await sources.addOwner(ProfileSources.nsCs, key, alreadyOnDevice: true);
    }
    active = 'p2';
    await cs.setEnabled('cs:A', false);
    expect(cs.isEnabled('cs:A'), isFalse);
    expect(names(), ['B']);
    active = kDefaultProfileId;
    expect(
      cs.isEnabled('cs:A'),
      isTrue,
      reason: 'the main profile is unaffected',
    );
    expect(names(), ['A', 'B']);
  });

  test('a profile on the main list cannot switch sources', () async {
    active = 'p3'; // uses primary
    await cs.setEnabled('cs:A', false);
    active = kDefaultProfileId;
    expect(cs.isEnabled('cs:A'), isTrue);
  });
}
