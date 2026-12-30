// The TV settings screen: categories on the left, their settings on the right,
// both driven with the remote. The phone hub has its own tests.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/anilist/anilist_service.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/locale/locale_controller.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/search_prefs.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/reading/reader_prefs.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/core/supabase/auth_user.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/core/theme/theme_controller.dart';
import 'package:watch_app/core/torrent/torrent_prefs.dart';
import 'package:watch_app/core/tracker/mal_service.dart';
import 'package:watch_app/core/tracker/simkl_service.dart';
import 'package:watch_app/core/tv/tv_focusable.dart';
import 'package:watch_app/core/tv/tv_settings_panel.dart';
import 'package:watch_app/core/ui/dock_visibility.dart';
import 'package:watch_app/features/auth/account_screen.dart';
import 'package:watch_app/features/settings/buffer_cache_screen.dart';
import 'package:watch_app/features/settings/settings_page_sections.dart';
import 'package:watch_app/core/tv/tv_list_focusable.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/settings/settings_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

// ── Minimal stubs ─────────────────────────────────────────────────────────────

class _SignedInAuthCubit extends AuthCubit {
  _SignedInAuthCubit() : super(SupabaseService()) {
    emit(
      const AuthState(
        status: AuthStatus.authenticated,
        user: AuthUser(id: 'test', name: 'Maya', email: 'maya@example.com'),
      ),
    );
  }
}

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

// ── Helpers ───────────────────────────────────────────────────────────────────

/// Registers the GetIt singletons needed for [SettingsScreen] with [AppMode.isTv].
Future<void> _registerStubs() async {
  await Hive.openBox(PlaybackPrefs.boxName);
  await Hive.openBox(SearchPrefs.boxName);
  await Hive.openBox(DownloadPrefs.boxName);
  await Hive.openBox(TorrentPrefs.boxName);
  await Hive.openBox(ThemeController.boxName);
  await ReaderPrefs.init();
  await ViewerProfileStore.init();
  final sl = GetIt.instance;
  sl
    ..registerSingleton<AppMode>(const AppMode(isTv: true))
    ..registerSingleton<SearchPrefs>(_StubSearchPrefs())
    ..registerSingleton<ProviderRegistry>(_StubProviderRegistry())
    ..registerSingleton<CloudStreamManager>(CloudStreamManager())
    ..registerSingleton<AniyomiManager>(AniyomiManager())
    ..registerSingleton<AniListService>(_StubAniList())
    ..registerSingleton<MalService>(_StubMal())
    ..registerSingleton<SimklService>(_StubSimkl())
    ..registerSingleton<PlaybackPrefs>(PlaybackPrefs())
    ..registerSingleton<DownloadPrefs>(DownloadPrefs())
    ..registerSingleton<TorrentPrefs>(TorrentPrefs())
    ..registerSingleton<ReaderPrefs>(ReaderPrefs());
  sl.registerSingleton<ViewerProfileStore>(ViewerProfileStore());
}

void _mockPathProvider(WidgetTester tester) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (call) async => '/tmp/test',
  );
}

Widget _buildUnderTest({
  required AuthCubit authCubit,
  required ActiveSourceCubit activeCubit,
}) => MultiBlocProvider(
  providers: [
    BlocProvider<AuthCubit>.value(value: authCubit),
    BlocProvider<ActiveSourceCubit>.value(value: activeCubit),
  ],
  child: MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: const SettingsScreen(),
  ),
);

// ── Tests ─────────────────────────────────────────────────────────────────────

/// Hive's file writes never finish on the test clock.
class _MemoryPlaybackPrefs extends PlaybackPrefs {
  @override
  int nextEpisodeCountdownSeconds = 30;

  @override
  Future<void> setNextEpisodeCountdownSeconds(int value) async {
    nextEpisodeCountdownSeconds = value;
  }

  @override
  List<String> playerInfoFields = const [];

  @override
  Future<void> setPlayerInfoFields(List<String> value) async =>
      playerInfoFields = value;

  @override
  String defaultQuality = 'auto';

  @override
  Future<void> setDefaultQuality(String value) async => defaultQuality = value;

  @override
  String defaultCategory = 'sub';

  @override
  Future<void> setDefaultCategory(String value) async =>
      defaultCategory = value;
}

void main() {
  late ActiveSourceCubit activeCubit;
  late Directory hiveDir;

  setUp(() async {
    hiveDir = await Directory.systemTemp.createTemp('settings_tv_test');
    Hive.init(hiveDir.path);
    await Hive.openBox(LocaleController.boxName);
    await LocaleController.init();
    await _registerStubs();
    activeCubit = ActiveSourceCubit();
  });

  tearDown(() async {
    await activeCubit.close();
    await GetIt.instance.reset();
    await Hive.close();
    await hiveDir.delete(recursive: true);
  });

  testWidgets('TV SettingsScreen keeps sign-in available inside Account', (
    tester,
  ) async {
    _mockPathProvider(tester);
    final authCubit = AuthCubit(SupabaseService());
    addTearDown(authCubit.close);
    GetIt.instance.registerSingleton<AuthCubit>(authCubit);

    await tester.pumpWidget(
      _buildUnderTest(authCubit: authCubit, activeCubit: activeCubit),
    );
    await tester.pumpAndSettle();

    expect(find.text('Zangetsu account'), findsOneWidget);
    // Says so on the row, and opens the account page.
    expect(find.text('Sign in'), findsOneWidget);

    await tester.tap(find.text('Zangetsu account'));
    await tester.pumpAndSettle();

    expect(find.byType(AccountScreen), findsOneWidget);
    expect(find.text('Sign in'), findsOneWidget);
  });

  /// The settings screen inside the space the TV shell gives it.
  Future<void> pumpTv(WidgetTester tester, {AuthCubit? auth}) async {
    _mockPathProvider(tester);
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final authCubit = auth ?? AuthCubit(SupabaseService());
    addTearDown(authCubit.close);
    if (!GetIt.instance.isRegistered<AuthCubit>()) {
      GetIt.instance.registerSingleton<AuthCubit>(authCubit);
    }
    await tester.pumpWidget(
      _buildUnderTest(authCubit: authCubit, activeCubit: activeCubit),
    );
    await tester.pumpAndSettle();
  }

  String? focusedRow() => FocusManager.instance.primaryFocus?.context
      ?.findAncestorWidgetOfExactType<TvSettingsRow>()
      ?.title;

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    if (key == LogicalKeyboardKey.select) {
      // A row ignores a second OK within 250 ms of real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 260)),
      );
    }
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const ok = LogicalKeyboardKey.select;

  Future<void> openCategory(WidgetTester tester, String name) async {
    for (var i = 0; i < 9 && focusedRow() != name; i++) {
      await press(tester, down);
    }
    expect(focusedRow(), name);
    await press(tester, ok);
  }

  /// Down until [name] has focus.
  Future<void> moveTo(WidgetTester tester, String name) async {
    for (var i = 0; i < 60 && focusedRow() != name; i++) {
      await press(tester, down);
    }
    expect(focusedRow(), name);
  }

  testWidgets('moving over the categories changes the right side live', (
    tester,
  ) async {
    await pumpTv(tester);
    expect(focusedRow(), 'Account');
    expect(find.text('Profiles'), findsOneWidget);

    for (final (category, row) in const [
      ('Sources', 'Zangetsu providers'),
      ('Playback', 'Default quality'),
      ('Subtitles', 'Subtitle style'),
      ('Storage', 'Clear provider cache'),
      ('Interface', 'Search style'),
      ('Advanced', 'Performance mode'),
      ('About', 'Contributors'),
    ]) {
      await press(tester, down);
      expect(focusedRow(), category);
      expect(find.text(row), findsOneWidget, reason: '$category: $row');
      expect(tester.takeException(), isNull);
    }
    await press(tester, down); // the last one; stays put
    expect(focusedRow(), 'About');
    await press(tester, up);
    expect(focusedRow(), 'Advanced');
  });

  testWidgets('Right and OK go in, Left and Back come out', (tester) async {
    await pumpTv(tester);
    await press(tester, right);
    expect(focusedRow(), 'Profiles');
    expect(shellBackIntercepted.value, isTrue);
    await press(tester, down);
    expect(focusedRow(), 'Zangetsu account');
    await press(tester, left);
    expect(focusedRow(), 'Account');
    expect(shellBackIntercepted.value, isFalse);

    await press(tester, ok);
    expect(focusedRow(), 'Profiles');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focusedRow(), 'Account');
    expect(shellBackIntercepted.value, isFalse);
  });

  testWidgets('never tells Android that Back has nothing to do', (
    tester,
  ) async {
    final handles = <Object?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
          handles.add(call.arguments);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await pumpTv(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    handles.clear(); // the test's own MaterialApp, which has no shell
    await openCategory(tester, 'Storage');
    await moveTo(tester, 'Buffer and cache');
    await press(tester, ok);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focusedRow(), 'Storage');
    expect(handles, isNot(contains(false)));
  });

  testWidgets('a switch flips in place and the help line explains it', (
    tester,
  ) async {
    await pumpTv(tester);
    await openCategory(tester, 'Playback');
    expect(focusedRow(), 'Default quality');
    await moveTo(tester, 'Resume playback');
    final l10n = AppLocalizations.of(tester.element(find.byType(Scaffold)));
    expect(find.text(l10n.continueFromWhereYouLeftOff), findsOneWidget);
    final prefs = GetIt.instance<PlaybackPrefs>();
    final before = prefs.autoResume;
    await tester.runAsync(() async {
      await tester.sendKeyEvent(ok);
      // The row redraws once the choice is saved.
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(prefs.autoResume, !before);
    expect(focusedRow(), 'Resume playback');
    // TalkBack says whether it is on.
    expect(
      tester.getSemantics(
        find.descendant(
          of: find.widgetWithText(TvSettingsRow, 'Resume playback'),
          matching: find.byType(TvFocusable),
        ),
      ),
      isSemantics(
        label: 'Resume playback',
        hasToggledState: true,
        isToggled: !before,
        isButton: true,
        hasTapAction: true,
      ),
    );
  });

  testWidgets('three or more choices open in the panel, two just flip', (
    tester,
  ) async {
    final prefs = _MemoryPlaybackPrefs();
    GetIt.instance.pushNewScope(
      init: (scope) => scope.registerSingleton<PlaybackPrefs>(prefs),
    );
    await pumpTv(tester);
    await openCategory(tester, 'Playback');

    await press(tester, ok); // Default quality
    expect(focusedRow(), 'Auto');
    expect(find.byType(Dialog), findsNothing);
    await press(tester, down);
    expect(focusedRow(), 'Highest');
    await press(tester, ok);
    expect(prefs.defaultQuality, 'highest');
    expect(focusedRow(), 'Default quality');

    // Left and Back leave a list without choosing.
    await press(tester, ok);
    expect(focusedRow(), 'Highest');
    await press(tester, left);
    expect(focusedRow(), 'Default quality');
    await press(tester, ok);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focusedRow(), 'Default quality');
    expect(prefs.defaultQuality, 'highest');

    await press(tester, down); // sub or dub
    final before = prefs.defaultCategory;
    final row = focusedRow();
    await press(tester, ok);
    expect(prefs.defaultCategory, before == 'sub' ? 'dub' : 'sub');
    expect(focusedRow(), row);
  });

  testWidgets('player info overlay is a list of switches in the panel', (
    tester,
  ) async {
    final prefs = _MemoryPlaybackPrefs();
    GetIt.instance.pushNewScope(
      init: (scope) => scope.registerSingleton<PlaybackPrefs>(prefs),
    );
    await pumpTv(tester);
    await openCategory(tester, 'Playback');
    await moveTo(tester, 'Player info overlay');
    await press(tester, ok);
    expect(find.byType(BottomSheet), findsNothing);
    expect(focusedRow(), kPlayerInfoFields[0].$2);
    await press(tester, down);
    await press(tester, ok);
    await press(tester, up);
    await press(tester, ok);
    await press(tester, left);
    expect(focusedRow(), 'Player info overlay');
    expect(prefs.playerInfoFields, [
      kPlayerInfoFields[0].$1,
      kPlayerInfoFields[1].$1,
    ]);
  });

  testWidgets('a settings page opens in the panel and comes back', (
    tester,
  ) async {
    await pumpTv(tester);
    await openCategory(tester, 'Storage');
    await moveTo(tester, 'Buffer and cache');
    await press(tester, ok);
    expect(find.byType(BufferCacheScreen), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget, reason: 'categories stay');
    expect(focusedRow(), isNotNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(BufferCacheScreen), findsNothing);
    expect(focusedRow(), 'Buffer and cache');
  });

  testWidgets('every TV playback setting has a place, none twice', (
    tester,
  ) async {
    await pumpTv(tester);
    // The page the categories take their rows from, drawn whole.
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const PlaybackSettingsScreen(loadCacheInfo: false),
      ),
    );
    await tester.binding.setSurfaceSize(const Size(960, 6000));
    await tester.pumpAndSettle();
    List<String> rows() => [
      for (final row in tester.widgetList<SettingsAnchoredRow>(
        find.byType(SettingsAnchoredRow),
      ))
        row.id,
    ];
    final all = rows();
    expect(all.length, greaterThan(25));

    final placed = <String>[];
    for (final part in TvPlaybackPart.values) {
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Material(
            child: SingleChildScrollView(
              child: PlaybackSettingsScreen(
                key: ValueKey(part),
                loadCacheInfo: false,
                tvPart: part,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      placed.addAll(rows());
    }
    expect(placed.toSet(), all.toSet());
    expect(placed.length, placed.toSet().length);
  });

  testWidgets('TV countdown picker saves a value and keeps its place', (
    tester,
  ) async {
    final prefs = _MemoryPlaybackPrefs();
    GetIt.instance.pushNewScope(
      init: (scope) => scope.registerSingleton<PlaybackPrefs>(prefs),
    );
    await pumpTv(tester);
    await openCategory(tester, 'Playback');
    await moveTo(tester, 'Next Episode countdown');
    await press(tester, ok);
    await press(tester, up);
    await press(tester, ok);
    expect(prefs.nextEpisodeCountdownSeconds, 29);
    expect(focusedRow(), 'Next Episode countdown');

    await press(tester, down);
    expect(focusedRow(), contains('filler'));
  });

  testWidgets(
    'TV SettingsScreen offers sync library only inside Zangetsu account',
    (tester) async {
      _mockPathProvider(tester);
      await tester.binding.setSurfaceSize(const Size(1280, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final authCubit = _SignedInAuthCubit();
      addTearDown(authCubit.close);
      GetIt.instance.registerSingleton<AuthCubit>(authCubit);

      await tester.pumpWidget(
        _buildUnderTest(authCubit: authCubit, activeCubit: activeCubit),
      );
      await tester.pumpAndSettle();

      expect(find.text('Signed in'), findsOneWidget);
      expect(find.text('maya@example.com'), findsNothing);

      expect(find.text('Sync library to cloud'), findsNothing);
      expect(find.text('Backup & Restore'), findsNothing);
      await tester.tap(find.text('Zangetsu account'));
      await tester.pumpAndSettle();

      expect(find.text('Sync library to cloud'), findsOneWidget);
      expect(find.text('maya@example.com'), findsOneWidget);
      expect(find.text('Maya'), findsOneWidget);
      expect(find.text('Signed in'), findsOneWidget);
      expect(
        find.ancestor(
          of: find.text('Sync library to cloud'),
          matching: find.byType(TvListFocusable),
        ),
        findsOneWidget,
      );
      expect(find.text('Backup & Restore'), findsOneWidget);
    },
  );

  testWidgets('TV SettingsScreen opens on the first category', (tester) async {
    _mockPathProvider(tester);
    final authCubit = AuthCubit(SupabaseService());
    addTearDown(authCubit.close);

    await tester.pumpWidget(
      _buildUnderTest(authCubit: authCubit, activeCubit: activeCubit),
    );
    await tester.pumpAndSettle();

    final focusables = tester
        .widgetList<TvFocusable>(find.byType(TvFocusable))
        .toList();

    expect(focusables, isNotEmpty);
    expect(focusables.first.autofocus, isTrue);
    // In the panel a page's own first row may ask for focus too; the panel
    // takes none until it is entered.
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<TvSettingsRow>()
          ?.title,
      'Account',
    );
  });

  testWidgets(
    'TV SettingsScreen category tiles carry a semanticLabel for TalkBack',
    (tester) async {
      _mockPathProvider(tester);
      await tester.binding.setSurfaceSize(const Size(1280, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final authCubit = AuthCubit(SupabaseService());
      addTearDown(authCubit.close);

      await tester.pumpWidget(
        _buildUnderTest(authCubit: authCubit, activeCubit: activeCubit),
      );
      await tester.pumpAndSettle();

      // SettingsTile wraps TV rows in TvListFocusable(semanticLabel: title) with
      // ExcludeSemantics on the visual child — one labeled node per row.
      final historyFocusable = tester.widget<TvListFocusable>(
        find.ancestor(
          of: find.text('History'),
          matching: find.byType(TvListFocusable),
        ),
      );
      expect(historyFocusable.semanticLabel, 'History');
    },
  );
}
