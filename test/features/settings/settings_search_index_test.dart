import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/settings/settings_search_index.dart';
import 'package:watch_app/features/settings/settings_hierarchy.dart';
import 'package:watch_app/l10n/app_localizations_en.dart';
import 'package:watch_app/l10n/app_localizations_fr.dart';

void main() {
  final en = AppLocalizationsEn();

  group('settings search index', () {
    test(
      'mobile playback anchors have a route and localized search result',
      () async {
        final dir = await Directory.systemTemp.createTemp();
        addTearDown(() async {
          await Hive.close();
          await dir.delete(recursive: true);
        });
        Hive.init(dir.path);
        await Hive.openBox(PlaybackPrefs.boxName);
        final prefs = PlaybackPrefs();
        await prefs.setShowNextEpisodePopup(true);
        await prefs.setMegaSkip(true);
        await prefs.setAutoTranslateSubtitles(true);
        await prefs.setSeekButtons(true);
        await prefs.setVideoShaderStyle('balanced');

        List<MobileSettingsResult> leavesOn({required bool android}) =>
            mobileSettingsLeaves(
              en,
              prefs,
              android: android,
              handheld: true,
              wallpaper: true,
              shadersReady: true,
              novelPaginated: true,
              listAnimations: true,
              signedIn: true,
              discord: true,
              remote: true,
            ).toList();
        final leaves = leavesOn(android: true);
        // Anime4K has other controls on iOS than on Android.
        const iosOnly = {'anime4kEnhancement', 'anime4kGPUTier'};
        expect(
          leavesOn(android: false).map((leaf) => leaf.anchor),
          containsAll(iosOnly),
        );
        final indexed = leaves.map((leaf) => leaf.anchor).toSet();
        final source = File(
          'lib/features/settings/settings_playback.dart',
        ).readAsStringSync();
        final visibleAnchors = RegExp(r"SettingsAnchoredRow\(\s*id: '([^']+)'")
            .allMatches(source)
            .map((m) => m.group(1)!)
            .toSet()
            .difference({
              'seekButton',
              'nativeTVPlayer',
              'tvDecoderMode',
              ...iosOnly,
            });
        expect(indexed, containsAll(visibleAnchors));
        final seekbar = leaves.singleWhere(
          (leaf) => leaf.anchor == 'seekbarStyle',
        );
        expect(seekbar.page, SettingsPageId.playerAppearance);
        expect(
          seekbar.breadcrumb,
          startsWith('Personalisation › Player appearance'),
        );
        expect(
          leaves
              .where((leaf) => leaf.matches('PiP'))
              .map((leaf) => leaf.anchor),
          contains('autoPictureInPicture'),
        );
      },
    );

    test('every leaf names a real category, and resolves to a title', () {
      const known = {
        LeafParent.playback,
        LeafParent.reader,
        LeafParent.appearance,
        LeafParent.privacy,
        LeafParent.storage,
        LeafParent.downloads,
        LeafParent.torboxInstant,
      };
      for (final l in settingsLeaves) {
        expect(known, contains(l.parentId));
        expect(l.title(en).trim(), isNotEmpty);
      }
    });

    // The two reports that started this: "autoplay" only found the Playback
    // folder, and "anime4k" found nothing at all.
    test('finds the settings that used to be unreachable', () {
      Iterable<String> hits(String q) =>
          settingsLeaves.where((l) => l.matches(q, en)).map((l) => l.title(en));

      expect(hits('autoplay'), contains('Autoplay next episode'));
      expect(hits('autoplay'), contains('Autoplay trailer'));
      expect(hits('anime4k'), contains('Anime4K Enhancement'));
      expect(hits('adaptive'), contains('Adaptive colour'));
    });

    test('finds Player Appearance and its controls under Playback', () {
      final playbackLeaves = settingsLeaves.where(
        (leaf) => leaf.parentId == LeafParent.playback,
      );
      for (final title in [
        en.sectionPlayerAppearance,
        en.playerUiStyle,
        en.playerGlassBlur,
        en.seekbarStyle,
        en.ambientPlayer,
      ]) {
        expect(
          playbackLeaves.any((leaf) => leaf.matches(title.toLowerCase(), en)),
          isTrue,
          reason: title,
        );
      }

      final fr = AppLocalizationsFr();
      expect(
        playbackLeaves.any(
          (leaf) => leaf.matches(fr.sectionPlayerAppearance.toLowerCase(), fr),
        ),
        isTrue,
      );
    });

    test('matches synonyms nobody spells out', () {
      Iterable<String> hits(String q) =>
          settingsLeaves.where((l) => l.matches(q, en)).map((l) => l.title(en));

      expect(hits('pip'), contains('Auto picture-in-picture'));
      expect(hits('scrobble'), contains('Auto-track'));
      expect(hits('oled'), contains('Pure black background'));
    });

    // The whole point of reading titles through l10n: a French user searching
    // French finds the setting, and the result reads in French.
    test('searches and reads in the active language', () {
      final fr = AppLocalizationsFr();
      final autoplay = settingsLeaves.firstWhere(
        (l) => l.title(en) == 'Autoplay next episode',
      );
      expect(autoplay.title(fr), isNot('Autoplay next episode'));
      expect(autoplay.matches(autoplay.title(fr).toLowerCase(), fr), isTrue);
    });
  });
}
