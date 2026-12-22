import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:watch_app/core/profiles/profile_local_data.dart';
import 'package:watch_app/core/profiles/profile_scope.dart';

/// Opens the boxes the way the app does: most as Box<Map>, two untyped.
Future<void> openProductionBoxes() async {
  await Hive.openBox<Map>('resume_positions');
  await Hive.openBox('list_status');
  await Hive.openBox('list_categories');
  await Hive.openBox<Map>('read_positions');
  await Hive.openBox<Map>('watch_history');
  await Hive.openBox<Map>('my_list');
  await Hive.openBox<Map>('read_history');
  await Hive.openBox('stats_activity');
}

void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('profile_data_test');
    Hive.init(dir.path);
    await openProductionBoxes();
  });

  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test('a profile with no keys anywhere has no local data', () async {
    expect(await profileHasLocalData('old-profile'), isFalse);
  });

  test(
    'a key in a typed or untyped box counts, only for that profile',
    () async {
      await Hive.box<Map>(
        'read_positions',
      ).put(profileScopedKey('old-profile', 'chapter-1'), {'page': 1});
      expect(await profileHasLocalData('old-profile'), isTrue);
      expect(await profileHasLocalData('other-profile'), isFalse);

      await Hive.box(
        'list_status',
      ).put(profileScopedKey('p2', 'show'), 'watching');
      expect(await profileHasLocalData('p2'), isTrue);

      await Hive.box(
        'stats_activity',
      ).put(profileScopedKey('p3', 'd:20261201'), {'e': 1});
      expect(await profileHasLocalData('p3'), isTrue);
    },
  );

  test(
    'the default profile is gone only when its whole plain-key bucket is empty',
    () async {
      expect(await profileHasLocalData(kDefaultProfileId), isFalse);
      await Hive.box<Map>('my_list').put('legacy-key', {'title': 'x'});
      expect(await profileHasLocalData(kDefaultProfileId), isTrue);
      // Another profile's scoped keys are not the default bucket.
      expect(await profileHasLocalData('old-profile'), isFalse);
    },
  );

  test('a box that is not open can never be ruled out', () async {
    await Hive.box('list_status').close();
    expect(await profileHasLocalData('old-profile'), isTrue);
  });
}
