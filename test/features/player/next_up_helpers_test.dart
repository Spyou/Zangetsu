import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/skip_service.dart';
import 'package:watch_app/features/player/next_up_helpers.dart';
import 'package:watch_app/l10n/app_localizations.dart';
import 'package:watch_app/features/player/phone_playback_launch.dart';

void main() {
  group('resolveOutroTriggerMs', () {
    test('prefers detected ending start when valid', () {
      final trigger = resolveOutroTriggerMs(
        skips: const [
          SkipInterval(
            start: Duration(seconds: 90),
            end: Duration(seconds: 180),
            type: 'op',
          ),
          SkipInterval(
            start: Duration(minutes: 21, seconds: 30),
            end: Duration(minutes: 23),
            type: 'ed',
          ),
        ],
        durationMs: const Duration(minutes: 24).inMilliseconds,
        countdownSeconds: 6,
      );
      expect(trigger, const Duration(minutes: 21, seconds: 30).inMilliseconds);
    });

    test('supports mixed-ed and outro types and ignores bogus early ed', () {
      final trigger = resolveOutroTriggerMs(
        skips: const [
          SkipInterval(
            start: Duration(seconds: 5),
            end: Duration(seconds: 95),
            type: 'ed',
          ),
          SkipInterval(
            start: Duration(minutes: 20),
            end: Duration(minutes: 22),
            type: 'mixed-ed',
          ),
        ],
        durationMs: const Duration(minutes: 22).inMilliseconds,
        countdownSeconds: 6,
      );
      expect(trigger, const Duration(minutes: 20).inMilliseconds);
    });

    test('falls back near end when no outro markers exist', () {
      final dur = const Duration(minutes: 24).inMilliseconds;
      final trigger6 = resolveOutroTriggerMs(
        skips: const [],
        durationMs: dur,
        countdownSeconds: 6,
      );
      expect(trigger6, dur - 12_000);

      final trigger20 = resolveOutroTriggerMs(
        skips: const [],
        durationMs: dur,
        countdownSeconds: 20,
      );
      expect(trigger20, dur - 24_000);
    });

    test('returns null for very short or unknown durations', () {
      expect(
        resolveOutroTriggerMs(
          skips: const [],
          durationMs: 20_000,
          countdownSeconds: 6,
        ),
        isNull,
      );
      expect(
        resolveOutroTriggerMs(
          skips: const [],
          durationMs: 0,
          countdownSeconds: 6,
        ),
        isNull,
      );
    });
  });

  group('formatDeduplicatedNextEpisodeTitle', () {
    String prefix(String n) => 'Ep $n';

    test('formats Ep X · Title without repeating prefix or duplicate tokens', () {
      const ep = Episode(
        id: '2',
        url: 'https://example.com/2',
        title: 'Ep 2 · Sukuna · Sukuna',
        number: 2,
      );
      expect(
        formatDeduplicatedNextEpisodeTitle(
          episode: ep,
          index: 1,
          epPrefix: prefix,
          showTitle: 'Jujutsu Kaisen',
        ),
        'Ep 2 · Sukuna',
      );
    });

    test('omits generic or show-identical episode names', () {
      const generic = Episode(
        id: '3',
        url: 'https://example.com/3',
        title: 'Episode 3',
        number: 3,
      );
      expect(
        formatDeduplicatedNextEpisodeTitle(
          episode: generic,
          index: 2,
          epPrefix: prefix,
        ),
        'Ep 3',
      );
      const sameAsShow = Episode(
        id: '4',
        url: 'https://example.com/4',
        title: 'Jujutsu Kaisen',
        number: 4,
      );
      expect(
        formatDeduplicatedNextEpisodeTitle(
          episode: sameAsShow,
          index: 3,
          epPrefix: prefix,
          showTitle: 'Jujutsu Kaisen',
        ),
        'Ep 4',
      );
    });
  });

  group('phonePlayerArgs next-up contract', () {
    test('carries popup toggle, clamped countdown, theme palette, and strings', () {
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
      );
      expect(args['showNextEpisodePopup'], isFalse);
      expect(
        args['nextEpisodeCountdownSeconds'],
        PlaybackPrefs.nextEpisodeCountdownMax,
      );
    });
  });

  testWidgets('palette and strings resolve from initState without throwing',
      (tester) async {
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
    expect(l10n, isNotNull);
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
