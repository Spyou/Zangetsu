import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/features/settings/settings_scaffold.dart';
import 'package:watch_app/core/ui/animation_prefs.dart';

void main() {
  test(
    'list removal defaults to disintegrate and saves the selection',
    () async {
      final directory = await Directory.systemTemp.createTemp('removal_prefs');
      Hive.init(directory.path);
      addTearDown(() async {
        await Hive.close();
        await directory.delete(recursive: true);
      });
      await AnimationPrefs.init();
      expect(AnimationPrefs.fadeListRemovals, isFalse);

      for (final fade in [true, false]) {
        await AnimationPrefs.setFadeListRemovals(fade);
        await Hive.close();
        await AnimationPrefs.init();
        expect(AnimationPrefs.fadeListRemovals, fade);
      }
    },
  );

  group('list animation style', () {
    test('defaults to rise', () {
      expect(AnimationPrefs.style, ListAnimStyle.rise);
    });

    test('an absent or unknown stored name falls back to the default', () {
      // An older install has nothing stored; a newer build could write a name
      // this one has never heard of. Neither should throw or blank the list.
      expect(AnimationPrefs.styleFromNameForTest(null), ListAnimStyle.rise);
      expect(
        AnimationPrefs.styleFromNameForTest('somethingNew'),
        ListAnimStyle.rise,
      );
    });

    test('known names round-trip', () {
      for (final s in ListAnimStyle.values) {
        expect(AnimationPrefs.styleFromNameForTest(s.name), s);
      }
    });
  });

  group('Animate lists switch', () {
    testWidgets('does not turn Settings transitions off', (tester) async {
      await tester.runAsync(() async {
        Hive.init(Directory.systemTemp.createTempSync('anim_prefs').path);
        await AnimationPrefs.setListAnimations(false);
      });
      addTearDown(() => AnimationPrefs.setListAnimations(true));
      Future<bool> enabled({required bool systemReduceMotion}) async {
        late bool value;
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(disableAnimations: systemReduceMotion),
            child: Builder(
              builder: (context) {
                value = settingsAnimationsEnabled(context);
                return const SizedBox();
              },
            ),
          ),
        );
        return value;
      }

      expect(AnimationPrefs.listAnimations, isFalse);
      expect(await enabled(systemReduceMotion: false), isTrue);
      expect(await enabled(systemReduceMotion: true), isFalse);
    });
  });
}
