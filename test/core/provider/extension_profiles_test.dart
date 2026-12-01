import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/mihon/mihon_manager.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';
import 'package:watch_app/core/profiles/profile_sources.dart';
import 'package:watch_app/core/provider/provider_manager.dart';

/// Aniyomi and Mihon per profile: the APK is installed once, each profile owns
/// its own list, and the file is only deleted with the last owner.
void main() {
  // Removing from a profile posts a snackbar, which needs the binding.
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  var active = kDefaultProfileId;
  late ProfileSources sources;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ext-profiles');
    Hive.init(dir.path);
    await Hive.openBox<dynamic>(ProfileSources.boxName);
    active = kDefaultProfileId;
    sources = ProfileSources(activeProfileId: () => active);
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('extensions installed before profiles belong to the main profile', () {
    final mihon = MihonManager(profiles: sources);
    final ani = AniyomiManager(profiles: sources);
    expect(mihon.owns('eu.kanade.tachiyomi.extension.en.x'), isTrue);
    expect(ani.owns('eu.kanade.tachiyomi.animeextension.en.y'), isTrue);
    active = 'p2'; // on primary by default: same list
    expect(mihon.owns('eu.kanade.tachiyomi.extension.en.x'), isTrue);
  });

  test('a profile with its own list only sees what it added', () async {
    final mihon = MihonManager(profiles: sources);
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    expect(mihon.owns('pkg.old'), isFalse, reason: 'not copied yet');
    await sources.addOwner(
      ProfileSources.nsMihon,
      'pkg.new',
      alreadyOnDevice: false,
    );
    expect(mihon.owns('pkg.new'), isTrue);
    active = kDefaultProfileId;
    expect(mihon.owns('pkg.new'), isFalse);
  });

  test('the APK is deleted only when the last owner removes it', () async {
    final mihon = MihonManager(profiles: sources);
    await sources.setUsesPrimary('p2', false);
    active = 'p2';
    await sources.addOwner(
      ProfileSources.nsMihon,
      'pkg.shared',
      alreadyOnDevice: true, // the main profile has it too
    );
    expect(await mihon.releaseExtension('pkg.shared'), isFalse, reason: 'kept');
    active = kDefaultProfileId;
    expect(mihon.owns('pkg.shared'), isTrue);
    expect(await mihon.releaseExtension('pkg.shared'), isTrue, reason: 'last');
  });

  test('a profile on the main list cannot remove anything', () async {
    final ani = AniyomiManager(profiles: sources);
    active = 'p3'; // uses primary
    expect(await ani.releaseExtension('pkg.a'), isFalse);
    active = kDefaultProfileId;
    expect(ani.owns('pkg.a'), isTrue);
  });

  test(
    'without profiles everything is shared and removal always deletes',
    () async {
      expect(await MihonManager().releaseExtension('pkg'), isTrue);
      expect(MihonManager().owns('pkg'), isTrue);
    },
  );
}
