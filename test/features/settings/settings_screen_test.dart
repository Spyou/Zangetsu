import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/anilist/anilist_service.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/search_prefs.dart';
import 'package:watch_app/core/network/source_proxy.dart';
import 'package:watch_app/core/privacy/incognito_mode.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/reading/manga_translation/manga_page_translation_models.dart';
import 'package:watch_app/core/reading/reader_prefs.dart';
import 'package:watch_app/core/torrent/torrent_prefs.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/core/locale/locale_controller.dart';
import 'package:watch_app/core/theme/theme_controller.dart';
import 'package:watch_app/core/ui/settings_widgets.dart';
import 'package:watch_app/features/settings/settings_scaffold.dart';
import 'package:watch_app/core/tracker/mal_service.dart';
import 'package:watch_app/core/tracker/simkl_service.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/profiles/viewer_profile_home_screen.dart';
import 'package:watch_app/features/settings/settings_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _SignedOutAuthCubit extends AuthCubit {
  _SignedOutAuthCubit() : super(SupabaseService()) {
    emit(const AuthState(status: AuthStatus.unauthenticated));
  }
}

// ── Minimal stubs (mirrors settings_screen_tv_test.dart / AppMode wiring) ────

class _StubSearchPrefs extends SearchPrefs {
  @override
  SearchLayout get layout => SearchLayout.vertical;
}

class _StubProviderRegistry implements ProviderRegistry {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  List<ProviderRegistryEntry> getAll() => const [];

  @override
  ProviderRegistryEntry? entryFor(String sourceId) => null;

  @override
  Set<String> nsfwSourceIds() => const {};
}

class _StubAniList implements AniListService {
  @override
  bool get isConnected => false;
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _StubMal implements MalService {
  @override
  bool get isConnected => false;
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _StubSimkl implements SimklService {
  @override
  bool get isConnected => false;
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _MangaTranslationReaderPrefs extends ReaderPrefs {
  String sourceLanguage = 'ja';
  String targetLanguage = 'en';
  MangaTranslationEngine engine = MangaTranslationEngine.online;
  MangaOnlineTranslationProvider provider =
      MangaOnlineTranslationProvider.google;

  @override
  String get mangaTranslationSourceLanguage => sourceLanguage;

  @override
  Future<void> setMangaTranslationSourceLanguage(String value) async {
    sourceLanguage = value;
  }

  @override
  String get mangaTranslationTargetLanguage => targetLanguage;

  @override
  Future<void> setMangaTranslationTargetLanguage(String value) async {
    targetLanguage = value;
  }

  @override
  MangaTranslationEngine get mangaTranslationEngine => engine;

  @override
  Future<void> setMangaTranslationEngine(MangaTranslationEngine value) async {
    engine = value;
  }

  @override
  MangaOnlineTranslationProvider get mangaOnlineTranslationProvider => provider;

  @override
  Future<void> setMangaOnlineTranslationProvider(
    MangaOnlineTranslationProvider value,
  ) async {
    provider = value;
  }
}

void _mockPathProvider(WidgetTester tester) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (call) async => '/tmp/test',
  );
}

void main() {
  late ActiveSourceCubit activeCubit;
  late Directory _hiveDir;

  setUp(() async {
    _hiveDir = await Directory.systemTemp.createTemp();
    Hive.init(_hiveDir.path);
    await Hive.openBox(DownloadPrefs.boxName);
    await Hive.openBox(TorrentPrefs.boxName);
    await Hive.openBox(ThemeController.boxName);
    await Hive.openBox(LocaleController.boxName);
    await LocaleController.init();
    await Hive.openBox(PlaybackPrefs.boxName);
    await ReaderPrefs.init();
    await ViewerProfileStore.init();
    final sl = GetIt.instance;
    sl
      ..registerSingleton<AppMode>(AppMode(isTv: false))
      ..registerSingleton<SearchPrefs>(_StubSearchPrefs())
      ..registerSingleton<ProviderRegistry>(_StubProviderRegistry())
      ..registerSingleton<AniListService>(_StubAniList())
      ..registerSingleton<MalService>(_StubMal())
      ..registerSingleton<SimklService>(_StubSimkl())
      ..registerSingleton<PlaybackPrefs>(PlaybackPrefs())
      ..registerSingleton<DownloadPrefs>(DownloadPrefs())
      ..registerSingleton<TorrentPrefs>(TorrentPrefs())
      ..registerSingleton<ReaderPrefs>(ReaderPrefs());
    sl.registerSingleton<ViewerProfileStore>(ViewerProfileStore());
    activeCubit = ActiveSourceCubit();
  });

  tearDown(() async {
    await activeCubit.close();
    await GetIt.instance.reset();
    await Hive.deleteFromDisk();
    if (_hiveDir.existsSync()) await _hiveDir.delete(recursive: true);
  });

  Future<void> _pumpSettings(
    WidgetTester tester, {
    bool showBackButton = false,
    bool openFromProfile = false,
  }) async {
    _mockPathProvider(tester);
    await tester.binding.setSurfaceSize(const Size(1000, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final authCubit = _SignedOutAuthCubit();
    addTearDown(authCubit.close);
    GetIt.instance.registerSingleton<AuthCubit>(authCubit);

    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>.value(value: authCubit),
          BlocProvider<ActiveSourceCubit>.value(value: activeCubit),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: openFromProfile
              ? const ViewerProfileHomeScreen()
              : SettingsScreen(showBackButton: showBackButton),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('mobile groups expose their destination rows', (tester) async {
    await _pumpSettings(tester);

    // The grouped hub exposes destinations in section order.
    const sections = [
      'Account & connectivity',
      'Content & media',
      'Personalisation',
      'Reading',
      'Playback & player',
      'General',
    ];
    var previousTop = -1.0;
    for (final section in sections) {
      final finder = find.text(section);
      expect(finder, findsOneWidget, reason: 'category: $section');
      final top = tester.getTopLeft(finder).dy;
      expect(top, greaterThan(previousTop), reason: 'order: $section');
      previousTop = top;
    }
    expect(
      tester.getTopLeft(find.text('Player appearance')).dy,
      greaterThan(tester.getTopLeft(find.text('Personalisation')).dy),
    );
    expect(
      tester.getTopLeft(find.text('Player appearance')).dy,
      lessThan(tester.getTopLeft(find.text('Reading')).dy),
    );
    for (final destination in const [
      'Connected services',
      'Sources',
      'Playback',
      'Downloads',
      'Interface',
      'Privacy & advanced',
      'About',
    ]) {
      expect(
        find.text(destination),
        findsOneWidget,
        reason: 'destination: $destination',
      );
    }
    // The profile is the card on top, the login is its own row; both say it.
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('settings-page-profiles')),
        matching: find.text('Home'),
      ),
      findsOneWidget,
    );
    expect(find.text('Zangetsu account'), findsOneWidget);
    expect(find.text('Sign in to sync'), findsNWidgets(2));
    expect(find.text('Switch'), findsNothing, reason: 'only one profile');
    // Notifications is Android-only (its sole entry), so its category is absent
    // on the non-Android test host.
    expect(find.text('Notifications'), findsNothing);
    // The individual settings live INSIDE their section now, not up top.
    expect(find.text('Providers'), findsNothing);
    expect(find.text('Storage'), findsNothing);
    expect(find.text('Backup & Restore'), findsNothing);
  });

  testWidgets('Source proxy can be saved and cleared from Network settings', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final proxy = SourceProxy();
    GetIt.instance.registerSingleton<SourceProxy>(proxy);
    await _pumpSettings(tester);

    final privacy = find.text('Privacy & advanced');
    await tester.ensureVisible(privacy);
    await tester.tap(privacy);
    await tester.pumpAndSettle();
    await tester.binding.setSurfaceSize(const Size(390, 780));
    await tester.pumpAndSettle();
    final entry = find.text('Source proxy');
    await tester.tap(entry);
    await tester.pumpAndSettle();
    await tester.tap(find.text('SOCKS5'));
    await tester.enterText(find.byType(TextField).first, 'localhost');
    final save = find.widgetWithText(FilledButton, 'Save');
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(proxy.config?.protocol, SourceProxyProtocol.socks5);
    expect(proxy.config?.endpoint, 'localhost:1080');
    expect(find.text('localhost:1080'), findsOneWidget);

    await tester.tap(entry);
    await tester.pumpAndSettle();
    final clear = find.widgetWithText(TextButton, 'Clear');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(proxy.config, isNull);
  });

  testWidgets('Player appearance summary follows the Player UI style', (
    tester,
  ) async {
    final prefs = GetIt.instance<PlaybackPrefs>();
    await tester.runAsync(
      () => prefs.setPlayerUiStyle(PlaybackPrefs.playerUiGlassDock),
    );
    await _pumpSettings(tester);
    final row = find.byKey(const ValueKey('settings-page-playerAppearance'));

    expect(
      find.descendant(of: row, matching: find.text('Nuvio Larp')),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.text('Classic'));
      await Hive.box(PlaybackPrefs.boxName).flush();
    });
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: row, matching: find.text('Classic')),
      findsOneWidget,
    );
  });

  testWidgets('route-pushed Settings shows a visible back button', (
    tester,
  ) async {
    GetIt.instance.registerSingleton<DiscordRpc>(DiscordRpc(Dio()));
    await _pumpSettings(tester, openFromProfile: true);
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();

    // The header is a plain scroll-away title + glass buttons, not an AppBar.
    expect(find.byIcon(Icons.arrow_back_ios_new_rounded), findsOneWidget);
    expect(find.text('Settings'), findsWidgets);
    expect(find.text('Settings.'), findsNothing);

    await tester.tap(find.text('Connected services'));
    await tester.pumpAndSettle();
    expect(find.text('Settings'), findsNothing);
    expect(find.text('Connected services'), findsWidgets);
    expect(find.text('Watch tracking'), findsOneWidget);
    expect(find.text('AniList'), findsOneWidget);
    expect(find.text('Not connected'), findsNWidgets(3));
    expect(find.text('Discord'), findsWidgets);
    expect(find.text('Off'), findsOneWidget);
    expect(find.text('Connections'), findsNothing);
    expect(find.text('Backup & Restore'), findsNothing);
    expect(find.text('Sync library to cloud'), findsNothing);
  });

  testWidgets(
    'profile card opens the viewer manager, Account row keeps sign-in available',
    (tester) async {
      await _pumpSettings(tester);

      await tester.tap(find.byKey(const ValueKey('settings-page-profiles')));
      await tester.pumpAndSettle();

      expect(find.text('Profiles'), findsWidgets);
      expect(find.text('Ask on launch'), findsOneWidget);
      expect(find.text('Current profile'), findsOneWidget);
      expect(find.text('Edit profile'), findsOneWidget);
      expect(find.text('Switch profile'), findsOneWidget);
      // Login no longer lives on the Profiles screen.
      expect(find.text('Sign in'), findsNothing);

      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Zangetsu account'));
      await tester.pumpAndSettle();

      expect(find.text('Not signed in'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Backup & Restore'), findsOneWidget);
      expect(find.text('Sync library to cloud'), findsNothing);
    },
  );

  testWidgets('switching from Profiles reuses the viewer picker', (
    tester,
  ) async {
    final profiles = GetIt.instance<ViewerProfileStore>();
    final leo = await tester.runAsync(() async {
      await profiles.loadForUser();
      return profiles.create('Leo', isKids: true);
    });
    await _pumpSettings(tester);

    // With a second profile the card can switch right away.
    await tester.tap(find.text('Switch'));
    await tester.pumpAndSettle();
    expect(find.text('Leo'), findsOneWidget);
    Navigator.of(tester.element(find.text('Leo'))).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('settings-page-profiles')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Switch profile'));
    await tester.pumpAndSettle();

    expect(find.text("Who's watching?"), findsOneWidget);
    await tester.runAsync(() async {
      final switched = Completer<void>();
      void onRevision() => switched.complete();
      profiles.revision.addListener(onRevision);
      try {
        await tester.tap(find.text('Leo').first);
        await switched.future.timeout(const Duration(seconds: 3));
      } finally {
        profiles.revision.removeListener(onRevision);
      }
    });
    await tester.pumpAndSettle();

    expect(profiles.activeId, leo!.id);
    expect(find.text('Current profile · Kids profile'), findsOneWidget);
    expect(find.byTooltip('Edit Home'), findsOneWidget);
    expect(find.byIcon(Icons.more_horiz_rounded), findsNothing);
    expect(find.text('Switch profile'), findsOneWidget);
    await tester.tap(find.text('Edit profile'));
    await tester.pumpAndSettle();
    expect(find.text('Delete profile'), findsOneWidget);
    await tester.tap(find.text('Delete profile'));
    await tester.pumpAndSettle();
    expect(find.text('Delete profile?'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel').last);
    await tester.pumpAndSettle();
    expect(profiles.activeId, leo.id);
  });

  testWidgets('tapping a category drills into its settings', (tester) async {
    await _pumpSettings(tester);

    await tester.tap(find.text('Sources'));
    await tester.pumpAndSettle();

    // The Sources section's tiles are now on screen.
    for (final t in const ['Manage sources', 'Source health']) {
      expect(find.text(t), findsOneWidget, reason: 'tile: $t');
    }
    expect(find.text('Active source'), findsNothing);
    // Other sections' rows are gone (we're on the Sources sub-page).
    expect(find.text('Downloads'), findsNothing);
    expect(find.text('About'), findsNothing);
  });

  test('Android Player uses its shipping label', () {
    final l10n = lookupAppLocalizations(const Locale('en'));

    expect(l10n.androidPlayer, 'Android Player');
  });

  testWidgets('Reading section has a Reader entry that opens reader defaults', (
    tester,
  ) async {
    await _pumpSettings(tester);

    expect(find.text('Manga reader'), findsOneWidget);
    expect(find.text('Novel reader'), findsOneWidget);
    await tester.tap(find.text('Manga reader'));
    await tester.pumpAndSettle();

    expect(find.text('Manga reader'), findsWidgets);
    expect(find.text('Novel reader'), findsNothing);
  });

  testWidgets('Manga page translation is configurable in Reader settings', (
    tester,
  ) async {
    final translationPrefs = _MangaTranslationReaderPrefs();
    GetIt.instance
      ..unregister<ReaderPrefs>()
      ..registerSingleton<ReaderPrefs>(translationPrefs);

    const translationChannel = MethodChannel('zangetsu/manga_translation');
    final methodCalls = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      translationChannel,
      (call) async {
        methodCalls.add(call.method);
        return switch (call.method) {
          'supportedOcrLanguages' ||
          'supportedOfflineLanguages' => ['ja', 'en', 'hi'],
          _ => null,
        };
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        translationChannel,
        null,
      ),
    );

    await _pumpSettings(tester);

    await tester.tap(find.text('Manga reader'));
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(SettingsTile, 'Manga page translation'),
      findsOneWidget,
    );
    await tester.tap(
      find.widgetWithText(SettingsTile, 'Manga page translation'),
    );
    await tester.pumpAndSettle();

    expect(find.text('Translate page'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('manga-translation-source')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('manga-translation-target')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('manga-translation-submit')),
      findsNothing,
    );

    await tester.tap(find.byKey(const ValueKey('manga-translation-source')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('manga-language-hi')));
    await tester.pumpAndSettle();
    Navigator.of(
      tester.element(find.byKey(const ValueKey('manga-translation-source'))),
    ).pop();
    await tester.pumpAndSettle();

    expect(translationPrefs.mangaTranslationSourceLanguage, 'hi');
    expect(methodCalls, ['supportedOcrLanguages', 'supportedOfflineLanguages']);
    expect(methodCalls, isNot(contains('recognize')));
    expect(methodCalls, isNot(contains('translateTexts')));
    expect(methodCalls, isNot(contains('downloadModels')));
  });

  testWidgets('Manga translation appearance opens from Reader settings', (
    tester,
  ) async {
    await _pumpSettings(tester);

    await tester.tap(find.text('Manga reader'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manga translation appearance'));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('manga-translation-appearance-preview')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('manga-translation-appearance-size')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('manga-translation-appearance-opacity')),
      findsOneWidget,
    );
  });

  testWidgets('a leaf opens, scrolls to the match, and highlights it', (
    tester,
  ) async {
    await _pumpSettings(tester);
    await tester.binding.setSurfaceSize(const Size(390, 740));
    await tester.pumpAndSettle();
    final prefs = GetIt.instance<PlaybackPrefs>();
    final original = prefs.autoSkipEd;

    await tester.tap(find.byKey(const ValueKey('settings-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      'auto skip ending',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Auto-skip ending'));
    await tester.pumpAndSettle();

    final target = find.byKey(const ValueKey('settings-search-highlight'));
    expect(target, findsOneWidget);
    expect(tester.getRect(target).bottom, lessThanOrEqualTo(740));
    expect(tester.getRect(target).top, greaterThan(56));
    final decoration =
        tester.widget<AnimatedContainer>(target).foregroundDecoration
            as BoxDecoration;
    expect(decoration.color, isNot(Colors.transparent));
    expect(prefs.autoSkipEd, original);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(
      (tester.widget<AnimatedContainer>(target).foregroundDecoration
              as BoxDecoration)
          .color,
      Colors.transparent,
    );
  });

  testWidgets('search cuts across every section (flat filtered list)', (
    tester,
  ) async {
    await _pumpSettings(tester);

    await tester.tap(find.byKey(const ValueKey('settings-search-button')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-search-field')),
      'backup',
    );
    await tester.pumpAndSettle();

    expect(find.text('Backup & Restore'), findsWidgets);
    expect(find.text('Manage sources'), findsNothing);
    await tester.tap(
      find.widgetWithText(SettingsTile, 'Backup & Restore').first,
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScaffold), findsOneWidget);
    expect(find.text('Backup & Restore'), findsWidgets);
  });

  testWidgets('mobile Settings toggles Incognito to the left of Search', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await Hive.openBox(IncognitoMode.boxName, bytes: Uint8List(0));
      await IncognitoMode.init();
    });
    addTearDown(() => Hive.box(IncognitoMode.boxName).close());
    await _pumpSettings(tester);
    await tester.pumpAndSettle();

    final toggle = find.byKey(const ValueKey('settings-incognito-button'));
    final search = find.byKey(const ValueKey('settings-search-button'));
    expect(tester.getRect(search).left - tester.getRect(toggle).right, 8);

    for (final enabled in [true, false]) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(IncognitoMode.on, enabled);
      expect(
        find.descendant(
          of: toggle,
          matching: find.byIcon(
            enabled
                ? Icons.visibility_off_rounded
                : Icons.visibility_off_outlined,
          ),
        ),
        findsOneWidget,
      );
    }
  });

  testWidgets(
    'mobile search opens from floating glass search button and closes cleanly',
    (tester) async {
      await _pumpSettings(tester);
      await tester.binding.setSurfaceSize(const Size(390, 720));
      await tester.pumpAndSettle();

      final searchButton = find.byKey(const ValueKey('settings-search-button'));
      final field = find.byKey(const ValueKey('settings-search-field'));
      final close = find.byKey(const ValueKey('settings-search-close'));
      expect(searchButton, findsOneWidget);
      expect(field, findsNothing);

      await tester.timedDrag(
        find.byType(Scrollable).first,
        const Offset(0, -420),
        const Duration(milliseconds: 450),
      );
      await tester.pumpAndSettle();
      expect(searchButton, findsOneWidget);

      // The bar slides away on the way down; a small drag up brings it back.
      await tester.timedDrag(
        find.byType(Scrollable).first,
        const Offset(0, 80),
        const Duration(milliseconds: 200),
      );
      await tester.pumpAndSettle();

      await tester.tap(searchButton);
      await tester.pumpAndSettle();
      expect(field, findsOneWidget);
      await tester.enterText(field, 'seekbar');
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(SettingsTile, 'Seekbar style'),
        findsOneWidget,
      );

      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(field, findsNothing);
      expect(searchButton, findsOneWidget);
    },
  );

  testWidgets(
    'search opens a nested settings editor and reveals the exact field',
    (tester) async {
      await _pumpSettings(tester);
      await tester.binding.setSurfaceSize(const Size(390, 720));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('settings-search-button')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('settings-search-field')),
        'subtitle outline width',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(SettingsTile, 'Outline width'));
      await tester.pumpAndSettle();
      final target = find.byKey(const ValueKey('settings-search-highlight'));
      expect(target, findsOneWidget);
      expect(tester.getRect(target).bottom, lessThanOrEqualTo(720));
    },
  );
}
