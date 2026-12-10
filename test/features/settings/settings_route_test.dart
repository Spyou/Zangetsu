import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/anilist/anilist_service.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/discord/discord_rpc.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/locale/locale_controller.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/core/playback/search_prefs.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/reading/reader_prefs.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/core/theme/app_theme.dart';
import 'package:watch_app/core/theme/theme_controller.dart';
import 'package:watch_app/core/torrent/torrent_prefs.dart';
import 'package:watch_app/core/tracker/mal_service.dart';
import 'package:watch_app/core/tracker/simkl_service.dart';
import 'package:watch_app/core/ui/settings_widgets.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/profiles/viewer_profile_home_screen.dart';
import 'package:watch_app/features/settings/settings_route.dart';
import 'package:watch_app/features/settings/settings_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _SignedOutAuthCubit extends AuthCubit {
  _SignedOutAuthCubit() : super(SupabaseService()) {
    emit(const AuthState(status: AuthStatus.unauthenticated));
  }
}

class _FakeContentModeCubit extends Cubit<ContentMode>
    implements ContentModeCubit {
  _FakeContentModeCubit(super.initial);

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSearchPrefs extends SearchPrefs {
  @override
  SearchLayout get layout => SearchLayout.vertical;
}

class _StubProviderRegistry implements ProviderRegistry {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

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
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubMal implements MalService {
  @override
  bool get isConnected => false;

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSimkl implements SimklService {
  @override
  bool get isConnected => false;

  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void _mockPathProvider(WidgetTester tester) {
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    (call) async => '/tmp/test',
  );
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      null,
    ),
  );
}

Finder _scoped(Type type, Finder? scope) => scope == null
    ? find.byType(type)
    : find.descendant(of: scope, matching: find.byType(type));

T _foregroundWidget<T extends Widget>(WidgetTester tester) => tester.widget<T>(
  find
      .descendant(
        of: find.byType(SettingsContainerForegroundTransition),
        matching: find.byType(T),
      )
      .first,
);

double _foregroundFadeOpacity(WidgetTester tester) =>
    _foregroundWidget<FadeTransition>(tester).opacity.value;

double _foregroundTransformScale(WidgetTester tester) =>
    _foregroundWidget<ScaleTransition>(tester).scale.value;

double _backgroundScale(WidgetTester tester, {Finder? scope}) {
  final transform = tester.widget<Transform>(
    find
        .descendant(
          of: _scoped(SettingsContainerBackgroundTransition, scope),
          matching: find.byType(Transform),
        )
        .first,
  );
  return transform.transform.storage[0];
}

double _backgroundScrimOpacity(WidgetTester tester, {Finder? scope}) {
  final scrimFinder = find.descendant(
    of: _scoped(SettingsContainerBackgroundTransition, scope),
    matching: find.byWidgetPredicate(
      (w) =>
          w is ColoredBox &&
          w.child == null &&
          w.color.r == 0.0 &&
          w.color.g == 0.0 &&
          w.color.b == 0.0,
    ),
  );
  if (scrimFinder.evaluate().isEmpty) return 0.0;
  return tester.widget<ColoredBox>(scrimFinder.first).color.a;
}

void main() {
  group('SettingsContainerExpandRoute', () {
    testWidgets(
      'composites an origin-aligned slide, scale and fade without clipping the page',
      (tester) async {
        final theme = buildAppTheme();
        late Rect capturedOrigin;

        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Align(
                alignment: const Alignment(0.0, 0.4),
                child: Builder(
                  builder: (rowContext) => SizedBox(
                    width: 320,
                    height: 64,
                    child: TextButton(
                      onPressed: () {
                        capturedOrigin = settingsNavigatorOriginRect(
                          rowContext,
                        )!;
                        final pushedRoute = SettingsContainerExpandRoute<void>(
                          originRect: capturedOrigin,
                          builder: (_) => Scaffold(
                            appBar: AppBar(title: const Text('Child')),
                            body: const Center(child: Text('Subpage')),
                          ),
                        );
                        pushSettingsRoute<void>(rowContext, pushedRoute);
                      },
                      child: const Text('Open'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));

        // Frame 0: MaterialApp's HeroController lays out the new route offstage
        // for one frame before revealing it onscreen at elapsed == 0ms.
        await tester.pump();
        await tester.pump();
        expect(
          find.descendant(
            of: find.byType(SettingsContainerForegroundTransition),
            matching: find.byType(Positioned),
          ),
          findsNothing,
        );
        final foreground = find.byType(SettingsContainerForegroundTransition);
        final clip = find.descendant(
          of: foreground,
          matching: find.byType(ClipRRect),
        );
        expect(clip, findsNothing);
        expect(_foregroundTransformScale(tester), 0.95);
        expect(_foregroundFadeOpacity(tester), 0.0);
        expect(
          _foregroundWidget<ScaleTransition>(tester).alignment,
          Alignment(
            2 * capturedOrigin.center.dx / 800 - 1,
            2 * capturedOrigin.center.dy / 600 - 1,
          ),
        );
        final startOffset = _foregroundWidget<SlideTransition>(
          tester,
        ).position.value;
        expect(startOffset.dx, closeTo(0, 0.001));
        expect(startOffset.dy, greaterThan(0));
        expect(
          find.descendant(
            of: foreground,
            matching: find.byType(RepaintBoundary),
          ),
          findsWidgets,
        );
        expect(
          find.descendant(
            of: find.byType(SettingsContainerBackgroundTransition),
            matching: find.byType(RepaintBoundary),
          ),
          findsWidgets,
        );

        await tester.pump(const Duration(milliseconds: 70));
        expect(_foregroundTransformScale(tester), inExclusiveRange(0.95, 1.0));
        expect(_foregroundFadeOpacity(tester), inExclusiveRange(0.0, 1.0));
        expect(
          _foregroundWidget<SlideTransition>(tester).position.value.dy,
          inExclusiveRange(0.0, startOffset.dy),
        );
        expect(_backgroundScale(tester), inExclusiveRange(0.97, 1.0));
        expect(_backgroundScrimOpacity(tester), inExclusiveRange(0.0, 0.35));
        expect(clip, findsNothing);

        await tester.pumpAndSettle();
        expect(find.text('Subpage'), findsOneWidget);
        expect(find.text('Open'), findsNothing);
        expect(_foregroundTransformScale(tester), 1.0);
        expect(_foregroundFadeOpacity(tester), 1.0);
        expect(
          _foregroundWidget<SlideTransition>(tester).position.value,
          Offset.zero,
        );

        await tester.tap(find.byType(BackButton));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        expect(_foregroundTransformScale(tester), inExclusiveRange(0.95, 1.0));
        expect(_foregroundFadeOpacity(tester), inExclusiveRange(0.0, 1.0));
        expect(_backgroundScale(tester), inExclusiveRange(0.97, 1.0));
        expect(clip, findsNothing);

        await tester.pumpAndSettle();
        expect(find.text('Open'), findsOneWidget);
        expect(find.text('Subpage'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'interrupts cleanly mid-flight and ignores rapid duplicate pushes',
      (tester) async {
        late BuildContext rootContext;
        var builtCount = 0;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Scaffold(
              body: Align(
                alignment: Alignment.center,
                child: Builder(
                  builder: (context) {
                    rootContext = context;
                    return TextButton(
                      onPressed: () {
                        pushSettingsRoute<void>(
                          context,
                          SettingsContainerExpandRoute<void>(
                            originRect: settingsNavigatorOriginRect(context),
                            builder: (_) {
                              builtCount++;
                              return const Scaffold(
                                body: Center(child: Text('Opened')),
                              );
                            },
                          ),
                        );
                      },
                      child: const Text('Launch'),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Launch'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 30));

        // Second rapid push from the covered route must be ignored cleanly.
        await pushSettingsRoute<void>(
          rootContext,
          SettingsContainerExpandRoute<void>(
            builder: (_) {
              builtCount++;
              return const Scaffold(body: Center(child: Text('Duplicate')));
            },
          ),
        );
        await tester.pump(const Duration(milliseconds: 40));

        // Pop mid-spring before forward expansion settles.
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 60));
        expect(
          find.byType(SettingsContainerForegroundTransition),
          findsOneWidget,
        );

        await tester.pumpAndSettle();
        expect(builtCount, 1);
        expect(find.text('Launch'), findsOneWidget);
        expect(find.text('Opened'), findsNothing);
        expect(find.text('Duplicate'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'falls back cleanly to Alignment.center when originRect is null and handles system back',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () => pushSettingsRoute<void>(
                      context,
                      SettingsContainerExpandRoute<void>(
                        builder: (_) => const Scaffold(
                          body: Center(child: Text('Centered')),
                        ),
                      ),
                    ),
                    child: const Text('Root'),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Root'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));

        expect(
          find.descendant(
            of: find.byType(SettingsContainerForegroundTransition),
            matching: find.byType(ClipRRect),
          ),
          findsNothing,
        );
        expect(
          _foregroundFadeOpacity(tester),
          allOf(greaterThan(0.0), lessThan(1.0)),
        );
        expect(
          _foregroundWidget<ScaleTransition>(tester).alignment,
          Alignment.center,
        );
        expect(_foregroundTransformScale(tester), inExclusiveRange(0.95, 1.0));
        expect(_backgroundScale(tester), inExclusiveRange(0.97, 1.0));

        await tester.pumpAndSettle();
        expect(find.text('Centered'), findsOneWidget);

        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        expect(
          _foregroundFadeOpacity(tester),
          allOf(greaterThan(0.0), lessThan(1.0)),
        );

        await tester.pumpAndSettle();
        expect(find.text('Root'), findsOneWidget);
        expect(find.text('Centered'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('iOS back swipe drives and dismisses the container', (
      tester,
    ) async {
      late SettingsContainerExpandRoute<void> route;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: TargetPlatform.iOS),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  route = SettingsContainerExpandRoute<void>(
                    originRect: const Rect.fromLTWH(20, 100, 200, 56),
                    builder: (_) => const Scaffold(body: Text('Destination')),
                  );
                  Navigator.of(context).push(route);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final drag = await tester.startGesture(const Offset(2, 300));
      await drag.moveBy(const Offset(30, 0));
      await drag.moveBy(const Offset(150, 0));
      await tester.pump();
      expect(route.animation!.value, inExclusiveRange(0.0, 1.0));
      expect(_foregroundTransformScale(tester), inExclusiveRange(0.95, 1.0));
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(route.animation!.status, AnimationStatus.completed);

      await tester.dragFrom(const Offset(2, 300), const Offset(650, 0));
      await tester.pumpAndSettle();
      expect(find.text('Open'), findsOneWidget);
    });

    testWidgets('reduced motion opens and closes without a timed transition', (
      tester,
    ) async {
      late SettingsContainerExpandRoute<void> route;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  route = SettingsContainerExpandRoute<void>(
                    builder: (_) => const Scaffold(body: Text('Instant')),
                  );
                  Navigator.of(context).push(route);
                },
                child: const Text('Go'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Go'));
      await tester.pump();
      expect(route.animation!.status, AnimationStatus.completed);
      expect(find.text('Instant'), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('Instant'), findsNothing);
      expect(find.text('Go'), findsOneWidget);
    });

    testWidgets(
      'captures Navigator Overlay originRect without offset drift and preserves mid-flight reverse opacity',
      (tester) async {
        late SettingsContainerExpandRoute<void> pushedRoute;
        late Rect capturedOrigin;
        late Rect expectedOverlayRect;

        await tester.pumpWidget(
          Padding(
            padding: const EdgeInsets.only(top: 28, left: 16),
            child: MaterialApp(
              theme: buildAppTheme(),
              home: Scaffold(
                appBar: AppBar(title: const Text('Shell')),
                body: Align(
                  alignment: Alignment.bottomRight,
                  child: Padding(
                    padding: const EdgeInsets.only(right: 20, bottom: 24),
                    child: Builder(
                      builder: (btnContext) => SizedBox(
                        width: 72,
                        height: 52,
                        child: TextButton(
                          onPressed: () {
                            final overlayBox =
                                Navigator.of(
                                      btnContext,
                                    ).overlay!.context.findRenderObject()!
                                    as RenderBox;
                            final btnBox =
                                btnContext.findRenderObject()! as RenderBox;
                            expectedOverlayRect =
                                btnBox.localToGlobal(
                                  Offset.zero,
                                  ancestor: overlayBox,
                                ) &
                                btnBox.size;
                            capturedOrigin = settingsNavigatorOriginRect(
                              btnContext,
                            )!;
                            pushedRoute = SettingsContainerExpandRoute<void>(
                              originRect: capturedOrigin,
                              builder: (_) => const Scaffold(
                                body: Center(child: Text('FromDock')),
                              ),
                            );
                            pushSettingsRoute<void>(btnContext, pushedRoute);
                          },
                          child: const Text('ProfileTab'),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('ProfileTab'));
        expect(capturedOrigin, expectedOverlayRect);
        expect(pushedRoute.originRect, expectedOverlayRect);

        await tester.pump();
        await tester.pump();
        final alignment = _foregroundWidget<ScaleTransition>(tester).alignment;
        final overlay = tester.getSize(find.byType(Overlay).first);
        expect(
          alignment,
          Alignment(
            2 * expectedOverlayRect.center.dx / overlay.width - 1,
            2 * expectedOverlayRect.center.dy / overlay.height - 1,
          ),
        );

        // Advance partway forward so content opacity is strictly in-flight,
        // then interrupt with Back and confirm no snap down to 0 on frame 1.
        await tester.pump(const Duration(milliseconds: 55));
        final prePopOpacity = _foregroundFadeOpacity(tester);
        expect(prePopOpacity, allOf(greaterThan(0.1), lessThan(1.0)));

        await tester.binding.handlePopRoute();
        await tester.pump();
        final postPopOpacity = _foregroundFadeOpacity(tester);
        expect(postPopOpacity, closeTo(prePopOpacity, 0.08));

        await tester.pumpAndSettle();
        expect(find.text('ProfileTab'), findsOneWidget);
        expect(find.text('FromDock'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('Settings flow origin-anchored expand & header stability', () {
    late ActiveSourceCubit activeCubit;
    late ContentModeCubit contentModeCubit;
    late Directory hiveDir;

    setUp(() async {
      hiveDir = await Directory.systemTemp.createTemp('settings_route_test');
      Hive.init(hiveDir.path);
      await Hive.openBox(DownloadPrefs.boxName);
      await Hive.openBox(TorrentPrefs.boxName);
      await Hive.openBox(ThemeController.boxName);
      await Hive.openBox(LocaleController.boxName);
      await LocaleController.init();
      await Hive.openBox(PlaybackPrefs.boxName);
      await Hive.openBox(DiscordRpc.boxName);
      await ReaderPrefs.init();
      await ViewerProfileStore.init();

      activeCubit = ActiveSourceCubit();
      contentModeCubit = _FakeContentModeCubit(ContentMode.anime);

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
        ..registerSingleton<ReaderPrefs>(ReaderPrefs())
        ..registerSingleton<ViewerProfileStore>(ViewerProfileStore())
        ..registerSingleton<ContentModeCubit>(contentModeCubit)
        ..registerSingleton<DiscordRpc>(DiscordRpc(Dio()));
    });

    tearDown(() async {
      await contentModeCubit.close();
      await activeCubit.close();
      await GetIt.instance.reset();
      await Hive.deleteFromDisk();
      if (hiveDir.existsSync()) await hiveDir.delete(recursive: true);
    });

    testWidgets(
      'opens from the tapped row and returns to the mobile Settings hub',
      (tester) async {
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
              theme: buildAppTheme(),
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(padding: const EdgeInsets.only(top: 24)),
                child: child!,
              ),
              home: const ViewerProfileHomeScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Open Settings from gear button and confirm originRect matches its
        // exact Overlay rect without status-bar offset drift.
        final gearFinder = find.ancestor(
          of: find.byTooltip('Settings'),
          matching: find.byType(IconButton),
        );
        final overlayBox =
            Navigator.of(
                  tester.element(gearFinder),
                ).overlay!.context.findRenderObject()!
                as RenderBox;
        final gearBox = tester.renderObject<RenderBox>(gearFinder);
        final expectedGearRect =
            gearBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
            gearBox.size;

        await tester.tap(gearFinder);
        await tester.pump();
        await tester.pump();
        final settingsRoute =
            ModalRoute.of(tester.element(find.byType(SettingsScreen)))
                as SettingsContainerExpandRoute<void>;
        expect(settingsRoute.originRect, expectedGearRect);
        expect(
          find.byType(SettingsContainerForegroundTransition),
          findsNothing,
        );

        await tester.pump(const Duration(milliseconds: 70));
        final entryScale = tester.widget<ScaleTransition>(
          find.ancestor(
            of: find.byType(SettingsScreen),
            matching: find.byType(ScaleTransition),
          ),
        );
        expect(entryScale.scale.value, inExclusiveRange(0.96, 1.0));
        final gearCenter = expectedGearRect.center;
        expect(
          entryScale.alignment,
          Alignment(
            2 * gearCenter.dx / overlayBox.size.width - 1,
            2 * gearCenter.dy / overlayBox.size.height - 1,
          ),
        );

        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        final rootBar = find.byType(AppBar);
        final expandedHeight = tester.getSize(rootBar).height;
        expect(expandedHeight, greaterThan(24 + kToolbarHeight));
        expect(tester.getTopLeft(rootBar).dy, 0);

        final sourcesTile = find.widgetWithText(SettingsTile, 'Sources');
        final sourcesBox = tester.renderObject<RenderBox>(sourcesTile);
        final expectedSourceRect =
            sourcesBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
            sourcesBox.size;
        await tester.tap(sourcesTile);
        await tester.pumpAndSettle();
        expect(find.text('Manage sources'), findsOneWidget);

        final sourcesRoute =
            ModalRoute.of(tester.element(find.text('Manage sources')))
                as SettingsContainerExpandRoute<void>;
        expect(sourcesRoute.originRect, expectedSourceRect);
        expect(tester.getSize(find.byType(AppBar)).height, expandedHeight);

        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('Settings'), findsWidgets);
        expect(find.text('Manage sources'), findsNothing);
        expect(tester.getRect(sourcesTile), expectedSourceRect);
      },
    );
  });
}
