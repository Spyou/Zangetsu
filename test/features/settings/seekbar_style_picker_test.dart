import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/settings/seekbar_style_picker.dart';
import 'package:watch_app/features/settings/settings_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

/// In-memory [PlaybackPrefs] double for widget tests so [PlaybackSettingsScreen]
/// taps do not issue real Hive disk I/O inside `FakeAsync` (real Hive writes
/// are covered in `test/core/playback/seekbar_style_pref_test.dart`).
class _FakePlaybackPrefs extends PlaybackPrefs {
  String _seekbarStyle = PlaybackPrefs.seekbarStyleNormal;

  @override
  String get defaultQuality => 'auto';

  @override
  String get defaultCategory => 'sub';

  @override
  double get defaultSpeed => 1.0;

  @override
  String get videoDecoder => 'copy';

  @override
  String get videoOutput => 'auto';

  @override
  String get videoShaderStyle => 'off';

  @override
  String get videoShaderTier => 'mid';

  @override
  String get externalPlayerPackage => '';

  @override
  String get externalPlayerLabel => '';

  @override
  bool get autoPlayerFallback => true;

  @override
  bool get autoResume => true;

  @override
  bool get askOnJump => false;

  @override
  bool get autoAddToMyList => true;

  @override
  bool get autoTrack => true;

  @override
  String get closeConfirmation => 'double_back';

  @override
  bool get autoplayNext => true;

  @override
  bool get showNextEpisodePopup => false;

  @override
  int get nextEpisodeCountdownSeconds =>
      PlaybackPrefs.nextEpisodeCountdownDefault;

  @override
  bool get autoSkipFiller => false;

  @override
  bool get autoplayTrailer => true;

  @override
  bool get trailerHd => false;

  @override
  bool get skipIntro => true;

  @override
  bool get parentalGuide => false;

  @override
  bool get autoSkipOp => false;

  @override
  bool get autoSkipRecap => false;

  @override
  bool get autoSkipEd => false;

  @override
  bool get megaSkip => false;

  @override
  int get megaSkipSeconds => 85;

  @override
  bool get seekButtons => false;

  @override
  int get tvSeekSeconds => 10;

  @override
  bool get keepScreenOn => true;

  @override
  String get playerOrientation => 'landscape';

  @override
  bool get portraitVideoEdgeToEdge => false;

  @override
  bool get ambientPlayer => true;

  @override
  String get seekbarStyle => _seekbarStyle;

  @override
  Future<void> setSeekbarStyle(String value) async {
    _seekbarStyle = PlaybackPrefs.normalizeSeekbarStyle(value);
  }

  @override
  bool get nativeTvPlayer => true;

  @override
  TvDecoderMode get tvDecoderMode => TvDecoderMode.hardwareFirst;

  @override
  bool get inAppMiniPlayer => true;

  @override
  bool get autoPip => true;

  @override
  List<String> get playerInfoFields => const <String>[];

  @override
  bool get alwaysShowQuality => false;

  @override
  int get doubleTapSeconds => 10;

  @override
  bool get gestureControls => true;

  @override
  bool get swipeSeek => true;

  @override
  bool get holdSpeed => true;

  @override
  bool get styledSubtitles => true;

  @override
  String get subtitleApiKey => '';

  @override
  String get subtitlePreference => '';

  @override
  bool get autoDownloadSubtitles => true;

  @override
  bool get autoTranslateSubtitles => false;

  @override
  String get translateSubtitleTo => '';
}

void main() {
  late _FakePlaybackPrefs prefs;

  // The settings screen reads many prefs the fake does not override, so give
  // them an empty real box (reads are sync, no disk I/O inside FakeAsync).
  setUpAll(() async {
    final dir = Directory.systemTemp.createTempSync('seekbar_style_test');
    Hive.init(dir.path);
    await Hive.openBox(PlaybackPrefs.boxName);
  });

  tearDownAll(() async {
    await Hive.close();
  });

  setUp(() async {
    prefs = _FakePlaybackPrefs();
    GetIt.instance
      ..registerSingleton<AppMode>(AppMode(isTv: false))
      ..registerSingleton<PlaybackPrefs>(prefs);
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  testWidgets(
    'SeekbarStylePicker displays Wavy and Normal cards and switches',
    (tester) async {
      var current = PlaybackPrefs.seekbarStyleWavy;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => SeekbarStylePicker(
                title: 'Seekbar style',
                currentStyle: current,
                wavyLabel: 'Wavy',
                normalLabel: 'Normal',
                onChanged: (next) => setState(() => current = next),
              ),
            ),
          ),
        ),
      );

      final handle = tester.ensureSemantics();

      expect(find.text('Seekbar style'), findsOneWidget);
      expect(find.text('Wavy'), findsOneWidget);
      expect(find.text('Normal'), findsOneWidget);
      expect(find.bySemanticsLabel('Wavy'), findsOneWidget);
      expect(find.bySemanticsLabel('Normal'), findsOneWidget);
      expect(find.byType(CustomPaint), findsAtLeastNWidgets(2));

      bool isCardSelected(String keyValue) {
        final semantics = tester.widget<Semantics>(
          find
              .ancestor(
                of: find.byKey(ValueKey(keyValue)),
                matching: find.byType(Semantics),
              )
              .first,
        );
        return semantics.properties.selected == true;
      }

      expect(isCardSelected('seekbar-style-wavy'), isTrue);
      expect(isCardSelected('seekbar-style-normal'), isFalse);

      await tester.tap(find.byKey(const ValueKey('seekbar-style-normal')));
      await tester.pumpAndSettle();
      expect(current, PlaybackPrefs.seekbarStyleNormal);

      expect(isCardSelected('seekbar-style-wavy'), isFalse);
      expect(isCardSelected('seekbar-style-normal'), isTrue);
      handle.dispose();
    },
  );

  testWidgets('PlaybackSettingsScreen persists seekbar style selection', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PlaybackSettingsScreen(loadCacheInfo: false),
      ),
    );
    await tester.pumpAndSettle();

    final normalCard = find.byKey(const ValueKey('seekbar-style-normal'));
    final wavyCard = find.byKey(const ValueKey('seekbar-style-wavy'));

    await tester.scrollUntilVisible(
      normalCard,
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(normalCard);
    await tester.pumpAndSettle();

    expect(prefs.seekbarStyle, PlaybackPrefs.seekbarStyleNormal);

    await tester.ensureVisible(wavyCard);
    await tester.pumpAndSettle();
    await tester.tap(wavyCard);
    await tester.pumpAndSettle();
    expect(prefs.seekbarStyle, PlaybackPrefs.seekbarStyleWavy);
    expect(tester.takeException(), isNull);
  });
}
