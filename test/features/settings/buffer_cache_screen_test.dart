import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/ui/settings_widgets.dart';
import 'package:watch_app/features/settings/buffer_cache_screen.dart';

class _Prefs extends PlaybackPrefs {
  bool nativeEnabled = false;
  bool diskEnabled = false;
  int nativeMb = 128;
  bool autoPrefetchTitle = true;
  bool precacheLink = true;
  bool prefetchNext = true;
  bool cacheNextEarly = false;
  bool autoSelectFirst = false;
  bool precacheStremio = false;
  @override
  bool get autoPrefetchOnTitleOpen => autoPrefetchTitle;
  @override
  bool get precachePrefetchedLink => precacheLink;
  @override
  bool get prefetchNextEpisode => prefetchNext;
  @override
  bool get cacheNextEpisodeEarly => cacheNextEarly;
  @override
  bool get autoSelectFirstPrefetchedLink => autoSelectFirst;
  @override
  bool get precacheStremioStreams => precacheStremio;
  @override
  Future<void> setAutoPrefetchOnTitleOpen(bool value) async {
    autoPrefetchTitle = value;
  }

  @override
  Future<void> setPrecachePrefetchedLink(bool value) async {
    precacheLink = value;
  }

  @override
  Future<void> setPrefetchNextEpisode(bool value) async {
    prefetchNext = value;
  }

  @override
  Future<void> setCacheNextEpisodeEarly(bool value) async {
    cacheNextEarly = value;
  }

  @override
  Future<void> setAutoSelectFirstPrefetchedLink(bool value) async {
    autoSelectFirst = value;
  }

  @override
  Future<void> setPrecacheStremioStreams(bool value) async {
    precacheStremio = value;
  }

  @override
  bool get phoneNativeCacheEnabled => nativeEnabled;
  @override
  bool get phoneDiskCacheEnabled => diskEnabled;
  @override
  int get phoneNativeCacheMb => nativeMb;
  @override
  int get phoneDiskCacheGb => 2;
  // The buffer group reads these; the stand-in has no storage box behind it.
  @override
  bool get customBufferEnabled => false;
  @override
  int get customBufMinSecs => 50;
  @override
  int get customBufMaxSecs => 60;
  @override
  int get customBufStartSecs => 3;
  @override
  int get customBufRebufferSecs => 5;
  @override
  int get customBufBackSecs => 30;
  @override
  int get customBufMemoryMb => 128;
  @override
  String get videoBufferSize => 'default';
  @override
  String get videoBufferLength => 'default';
  @override
  Future<void> setPhoneNativeCacheEnabled(bool value) async {
    nativeEnabled = value;
  }

  @override
  Future<void> setPhoneDiskCacheEnabled(bool value) async {
    diskEnabled = value;
  }

  @override
  Future<void> setPhoneNativeCacheMb(int value) async {
    nativeMb = value;
  }
}

void main() {
  const channel = MethodChannel('zangetsu/phone_player');
  late _Prefs prefs;
  final calls = <String>[];
  setUp(() async {
    prefs = _Prefs();
    sl.registerSingleton<PlaybackPrefs>(prefs);
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return call.method == 'cacheInfo'
              ? {'nativeLimitMb': 256, 'javaLimitMb': 64, 'diskBytes': 1048576}
              : false;
        });
  });
  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    await sl.reset();
  });

  testWidgets(
    'disk cache slider is opt-in and limited; memory cache is a switch',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: BufferCacheScreen()));
      await tester.pumpAndSettle();
      // Only the disk cache has a slider. The memory cache is just a switch (its
      // size is automatic), and the buffer sliders appear when Custom is on.
      final sliders = find.byType(Slider);
      expect(sliders, findsOneWidget);
      expect(tester.widget<Slider>(sliders).max, 20);
      expect(tester.widget<Slider>(sliders).onChanged, isNull);
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(prefs.phoneNativeCacheEnabled, isTrue);
      expect(find.text('Player buffer'), findsNothing);
      expect(prefs.videoBufferSize, 'default');
      expect(prefs.videoBufferLength, 'default');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('busy cache clear is explained and does not report success', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: BufferCacheScreen()));
    await tester.pumpAndSettle();
    final clear = find.text('Clear playback cache');
    // The page is longer now (buffer group in the middle): scroll to the row.
    await tester.scrollUntilVisible(clear, 300);
    await tester.pumpAndSettle();
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(calls, contains('clearPlaybackCache'));
    expect(
      find.text('Close the Android player before clearing its playback cache.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'unavailable memory cache can still be turned off after restore',
    (tester) async {
      prefs.nativeEnabled = true;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            channel,
            (_) async => {
              'nativeLimitMb': 0,
              'javaLimitMb': 64,
              'diskBytes': 0,
              'cacheError': true,
            },
          );
      await tester.pumpWidget(const MaterialApp(home: BufferCacheScreen()));
      await tester.pumpAndSettle();
      // memory cache, custom buffer, disk cache
      expect(find.byType(Switch), findsNWidgets(3));
      await tester.tap(find.byType(Switch).first);
      await tester.pumpAndSettle();
      expect(prefs.phoneNativeCacheEnabled, isFalse);
      expect(tester.takeException(), isNull);
    },
  );
  for (final direction in TextDirection.values) {
    testWidgets(
      'cache cards fit a narrow $direction screen with readable descriptions',
      (tester) async {
        tester.view.physicalSize = const Size(360, 1000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            home: Directionality(
              textDirection: direction,
              child: MediaQuery(
                data: const MediaQueryData(textScaler: TextScaler.linear(1.3)),
                child: const BufferCacheScreen(),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final memoryCard = find
            .ancestor(
              of: find.byType(Switch).first,
              matching: find.byType(SettingsCard),
            )
            .first;
        final surface = find
            .descendant(of: memoryCard, matching: find.byType(Material))
            .first;
        expect(tester.getRect(surface).left, 16);
        expect(tester.getRect(surface).right, 344);
        final description = find.text(
          'Keep playback buffers in native memory instead of the Java heap, so large files can buffer further without memory pressure. Use more RAM.',
        );
        expect(tester.widget<Text>(description).maxLines, isNull);
        final diskCard = find
            .ancestor(
              of: find.byType(Slider).last,
              matching: find.byType(SettingsCard),
            )
            .first;
        final clearCard = find
            .ancestor(
              of: find.text('Clear playback cache'),
              matching: find.byType(SettingsCard),
            )
            .first;
        expect(
          Directionality.of(tester.element(find.byType(Slider).first)),
          TextDirection.ltr,
        );
        await tester.scrollUntilVisible(
          find.text('Clear playback cache'),
          150,
          scrollable: find.byType(Scrollable).first,
        );
        expect(
          tester.getRect(clearCard).top - tester.getRect(diskCard).bottom,
          greaterThanOrEqualTo(12),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('renders and updates prefetch & pre-caching toggles', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: BufferCacheScreen()));
    await tester.pumpAndSettle();

    final titleToggle = find.text('Auto-prefetch links on title open');
    await tester.scrollUntilVisible(titleToggle, 200);
    expect(titleToggle, findsOneWidget);
    expect(find.text('Pre-cache prefetched link (2–5s)'), findsOneWidget);
    expect(find.text('Pre-fetch & buffer next episode'), findsOneWidget);
    expect(find.text('Cache next episode early (4–10s)'), findsOneWidget);

    final autoSelectText = find.text('Auto-select first prefetched link');
    await tester.scrollUntilVisible(autoSelectText, 200);
    expect(autoSelectText, findsOneWidget);
    final precacheStremioText = find.text('Pre-cache Stremio streams (2–5s)');
    await tester.scrollUntilVisible(precacheStremioText, 200);
    expect(precacheStremioText, findsOneWidget);

    final earlyRow = find.ancestor(
      of: find.text('Cache next episode early (4–10s)'),
      matching: find.byType(SettingsTile),
    );
    await tester.ensureVisible(earlyRow);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: earlyRow, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(prefs.cacheNextEpisodeEarly, isTrue);

    final autoSelectRow = find.ancestor(
      of: autoSelectText,
      matching: find.byType(SettingsTile),
    );
    await tester.ensureVisible(autoSelectRow);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: autoSelectRow, matching: find.byType(Switch)));
    await tester.pumpAndSettle();
    expect(prefs.autoSelectFirstPrefetchedLink, isTrue);

    final stremioCacheRow = find.ancestor(
      of: precacheStremioText,
      matching: find.byType(SettingsTile),
    );
    await tester.ensureVisible(stremioCacheRow);
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: stremioCacheRow, matching: find.byType(Switch)),
    );
    await tester.pumpAndSettle();
    expect(prefs.precacheStremioStreams, isTrue);
    expect(tester.takeException(), isNull);
  });
}
