import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/player/next_up_helpers.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';
import 'package:watch_app/l10n/app_localizations.dart';

void main() {
  group('cleanNextEpisodeTitleText', () {
    test('keeps a real episode name', () {
      const ep = Episode(
        id: '2',
        url: 'https://example.com/2',
        title: 'Sapphire Berry',
        number: 2,
      );
      expect(
        cleanNextEpisodeTitleText(
          episode: ep,
          index: 1,
          showTitle: 'Fool Night',
        ),
        'Sapphire Berry',
      );
    });

    test('drops generic and show-identical names', () {
      const generic = Episode(
        id: '3',
        url: 'https://example.com/3',
        title: 'Episode 3',
        number: 3,
      );
      expect(cleanNextEpisodeTitleText(episode: generic, index: 2), '');
      const sameAsShow = Episode(
        id: '4',
        url: 'https://example.com/4',
        title: 'Fool Night',
        number: 4,
      );
      expect(
        cleanNextEpisodeTitleText(
          episode: sameAsShow,
          index: 3,
          showTitle: 'Fool Night',
        ),
        '',
      );
    });
  });

  test('phonePlayerArgs carries the card settings, clamped and typed', () {
    final args = phonePlayerArgs(
      title: 'Show',
      episodeLabel: 'Episode 1',
      episodeLabels: const ['Episode 1', 'Episode 2'],
      startIndex: 0,
      accentColor: 0xFFFF4D57,
      softwareDecoding: false,
      defaultSpeed: 1.0,
      bufferParams: const {},
      subtitleScale: 1.0,
      subtitleFgColor: 0xFFFFFFFF,
      subtitleBgColor: 0x00000000,
      subtitleEdgeColor: 0xFF000000,
      subtitlePreference: '',
      autoResume: true,
      keepScreenOn: true,
      autoplayNext: true,
      showNextEpisodePopup: false,
      nextEpisodeCountdownSeconds: 45,
      seekSeconds: 10,
      episodeThumbs: const ['a', ''],
      episodeNumbers: const [1, 2],
      episodeCleanTitles: const ['', 'Two'],
      nextUpColors: NextUpThemePalette.defaults().toNativeMap(),
      nextUpStrings: const {'headerTemplate': 'UP NEXT · {seconds}s'},
    );
    expect(args['showNextEpisodePopup'], isFalse);
    expect(
      args['nextEpisodeCountdownSeconds'],
      PlaybackPrefs.nextEpisodeCountdownMax,
    );
    expect(args['episodeNumbers'], [1, 2]);
    expect(args['episodeCleanTitles'], ['', 'Two']);
    expect(
      (args['nextUpColors'] as Map).containsKey('nextUpPrimaryColor'),
      isTrue,
    );
  });

  test('the card strings carry a seconds slot and an episode slot', () {
    final strings = nextUpStringsMap(
      lookupAppLocalizations(const Locale('en')),
    );
    expect(strings['headerTemplate'], contains('{seconds}'));
    expect(strings['epPrefixTemplate'], contains('__NUM__'));
  });

  // launchPhonePlayback runs from PlayerScreen.initState, where reading Theme
  // or Localizations from the context throws in debug builds. This used to
  // stop the player from opening.
  testWidgets('palette and strings resolve from initState without throwing', (
    tester,
  ) async {
    NextUpThemePalette? palette;
    AppLocalizations? l10n;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: _InitStateProbe(
          onInit: (context) {
            palette = nextUpPaletteFor(context);
            l10n = nextUpL10nFor(context);
          },
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(palette, isNotNull);
    expect(nextUpStringsMap(l10n!), isNotEmpty);
  });
}

class _InitStateProbe extends StatefulWidget {
  const _InitStateProbe({required this.onInit});
  final void Function(BuildContext context) onInit;

  @override
  State<_InitStateProbe> createState() => _InitStateProbeState();
}

class _InitStateProbeState extends State<_InitStateProbe> {
  @override
  void initState() {
    super.initState();
    widget.onInit(context);
  }

  @override
  Widget build(BuildContext context) => const SizedBox();
}
