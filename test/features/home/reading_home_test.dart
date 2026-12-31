// Task 12 Parts A + B:
//  - Home's Continue Watching row swaps to Continue Reading in a reading
//    mode (manga/novel), fed by ReadHistory; anime mode renders exactly
//    today's WatchHistory-backed row (ContinueWatchingRow/ContinueSection,
//    home_screen.dart + continue_section.dart).
//  - My List's grid filters by ContentMode.matchesProvider(item.type); the
//    anime-mode filter UI (segmented control, type-filter sheet) is
//    untouched — matchesProvider is a no-op there (anime OR movie).
//
// ContinueWatchingRow/ContinueReadingRow (the actual card content — title,
// subtitle, tap wiring) are pumped directly against a resolved list.
// ContinueSection's unopened-box guard is exercised without opening a real
// Hive box; its LIVE branch selection (box open, real
// ValueListenableBuilder mount) is exercised in the group below with
// `tester.runAsync()` — real Hive I/O called directly inside a `testWidgets`
// body (no runAsync) hangs indefinitely in this environment (bare
// `Hive.init`/`openBox`, nothing feature-specific); `runAsync` is the
// standard Flutter-test fix for exactly this class of hang, and it works
// here. See task-12-report.md for the full writeup.
//
// The real HomeScreen isn't pumped at all — its initState fires a one-time,
// un-DI'd update-check + real network call (UpdateService()) and opens
// community/announcement Hive boxes, none of which this feature touches.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/watch_status.dart';
import 'package:watch_app/core/playback/list_status_store.dart';
import 'package:watch_app/core/playback/category_store.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/series_groups.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/reading/read_history.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/supabase/auth_user.dart';
import 'package:watch_app/core/supabase/supabase_service.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/core/ui/content_row.dart';
import 'package:watch_app/core/ui/continue_card.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/home/continue_section.dart';
import 'package:watch_app/features/home/home_screen.dart' show readerFor;
import 'package:watch_app/features/home/my_list_screen.dart';
import 'package:watch_app/features/home/library_tabs.dart';
import 'package:watch_app/features/reader/manga_reader_screen.dart';
import 'package:watch_app/features/reader/novel_reader_screen.dart';

// ── Shared fakes ─────────────────────────────────────────────────────────────

/// Bare [ContentModeCubit] stand-in: real [Cubit] behaviour (emit/state/
/// stream) via `extends`, everything ContentModeCubit-specific (setMode,
/// etc.) unreachable via `noSuchMethod` — nothing under test calls those.
class _FakeContentModeCubit extends Cubit<ContentMode>
    implements ContentModeCubit {
  _FakeContentModeCubit(super.initial);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeMyListStore implements MyListStore {
  _FakeMyListStore(this._items) : revision = ValueNotifier<int>(0);
  final List<MediaItem> _items;

  @override
  final ValueNotifier<int> revision;

  @override
  List<MediaItem> all() => List<MediaItem>.from(_items);

  @override
  bool contains(MediaItem m) => _items.any((i) => i.id == m.id);

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeListStatusStore implements ListStatusStore {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  @override
  WatchStatus? statusOf(MediaItem m) => null;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Bare authenticated [AuthCubit] stand-in — only needed to reach
/// MyListScreen's `_empty()` branch (gated on `context.watch<AuthCubit>()`),
/// which the existing mode-filter tests never hit (their fixture list is
/// never actually empty).
class _FakeAuthCubit extends Cubit<AuthState> implements AuthCubit {
  _FakeAuthCubit(super.initial);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route);
  }
}

class _CountingCategoryStore implements CategoryStore {
  @override
  final revision = ValueNotifier<int>(0);
  @override
  String get profileId => 'profile';
  int reads = 0;
  bool member = true;
  @override
  List<ListCategory> all() => const [
    ListCategory(id: 'cat', name: 'Favorites', position: 0, kind: 'anime'),
  ];
  @override
  Set<String> categoriesOf(MediaItem item) {
    reads++;
    return member ? {'cat'} : {};
  }

  @override
  bool isIn(MediaItem item, String id) => member && id == 'cat';
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeSeriesGroupStore implements SeriesGroupStore {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
  @override
  List<SeriesGroup> all() => const [];
  @override
  SeriesGroup? groupOf(String key) => null;
  @override
  Future<void> purgeTitle(String key) async {}
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  // ── Part A: Continue Watching / Continue Reading row content ─────────────
  // Pumped directly (no Hive) — this is what actually renders the card.

  group('ContinueWatchingRow / ContinueReadingRow content', () {
    // ContentRow wraps every card in RevealItem, which reads sl<AppMode>()
    // unconditionally (list-animation gating) — needed even though nothing
    // in these tests is TV-specific.
    setUp(() async {
      await sl.reset();
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    });

    tearDown(() async {
      await sl.reset();
    });

    testWidgets(
      'ContinueWatchingRow renders the title, an Episode subtitle, resumes '
      'on tap/long-press, and passes every ContinueCard/ContentRow param '
      'through unchanged — the anime row, unchanged (regression)',
      (tester) async {
        HistoryEntry? resumed;
        HistoryEntry? longPressed;
        final entry = HistoryEntry(
          sourceId: 'src',
          showId: 'show1',
          showTitle: 'Anime Show',
          cover: 'https://example.com/cover.jpg',
          coverHeaders: const {'x-h': '1'},
          thumbnail: 'https://example.com/thumb.jpg',
          showUrl: '/show1',
          category: 'sub',
          episodeId: 'e1',
          episodeNumber: 3,
          episodeUrl: '/e1',
          position: const Duration(minutes: 6),
          duration: const Duration(minutes: 24),
          updatedAt: 1,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  ContinueWatchingRow(
                    history: [entry],
                    onSeeAll: () {},
                    onResume: (e, _) => resumed = e,
                    onLongPress: (e) => longPressed = e,
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Continue Watching'), findsOneWidget);
        expect(find.text('Episode 3'), findsOneWidget);

        // Pin every ContinueCard param the move could have dropped/swapped.
        final card = tester.widget<ContinueCard>(find.byType(ContinueCard));
        expect(card.imageUrl, entry.thumbnail); // thumbnail wins over cover
        expect(card.headers, entry.coverHeaders);
        expect(card.progress, 0.25); // 6min / 24min
        expect(card.cellWidth, 190);

        // Row geometry — compact 16:9 landscape (episode thumbnails).
        final row = tester.widget<ContentRow>(find.byType(ContentRow));
        expect(row.itemWidth, 190);
        expect(row.itemHeight, 107);

        await tester.tap(find.text('Anime Show'));
        expect(resumed?.showId, 'show1');

        await tester.longPress(find.text('Anime Show'));
        expect(longPressed?.showId, 'show1');
      },
    );

    testWidgets(
      'ContinueWatchingRow falls back to the portrait cover when there is '
      'no episode thumbnail',
      (tester) async {
        final entry = HistoryEntry(
          sourceId: 'src',
          showId: 'show1',
          showTitle: 'Anime Show',
          cover: 'https://example.com/cover.jpg',
          showUrl: '/show1',
          category: 'sub',
          episodeId: 'e1',
          episodeNumber: null,
          episodeUrl: '/e1',
          position: Duration.zero,
          duration: const Duration(minutes: 24),
          updatedAt: 1,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  ContinueWatchingRow(
                    history: [entry],
                    onSeeAll: () {},
                    onResume: (_, _) {},
                    onLongPress: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final card = tester.widget<ContinueCard>(find.byType(ContinueCard));
        expect(card.imageUrl, entry.cover);
      },
    );

    testWidgets(
      'ContinueWatchingRow renders nothing for an empty history (regression '
      '— matches the original "hide when empty" behaviour)',
      (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  ContinueWatchingRow(
                    history: const [],
                    onSeeAll: () {},
                    onResume: (_, _) {},
                    onLongPress: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Continue Watching'), findsNothing);
      },
    );

    testWidgets('ContinueReadingRow renders the title, a Chapter subtitle, and '
        'resumes on tap', (tester) async {
      ReadEntry? resumed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                ContinueReadingRow(
                  history: [
                    ReadEntry(
                      sourceId: 'src',
                      showId: 'show2',
                      title: 'Novel Title',
                      chapterId: 'c5',
                      chapterNumber: 5,
                      chapterUrl: '/c5',
                      pos: 3,
                      total: 20,
                      updatedMs: 1,
                      type: ProviderType.novel,
                    ),
                  ],
                  onResumeReading: (e) => resumed = e,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Continue Reading'), findsOneWidget);
      expect(find.text('Chapter 5 · 15%'), findsOneWidget);
      expect(find.text('Continue Watching'), findsNothing);

      // Compact horizontal "keep reading" chip — its own small shape, NOT
      // Continue Watching's 230x129 landscape card (which would letterbox a
      // portrait cover) and not the full-poster card either.
      final row = tester.widget<ContentRow>(find.byType(ContentRow));
      expect(row.itemWidth, 240);
      expect(row.itemHeight, 68);
      expect(find.byType(ContinueReadingCard), findsOneWidget);
      expect(find.byType(ContinueCard), findsNothing); // not the anime card

      await tester.tap(find.text('Novel Title'));
      expect(resumed?.showId, 'show2');
    });
  });

  testWidgets('a long title fits the reading card at the largest text size', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: Center(
            child: SizedBox(
              width: 240,
              height: 68,
              child: ContinueReadingCard(
                title: 'Reincarnation Of The Strongest Sword God, Again',
                subtitle: 'Chapter 2545',
                progress: 0.001,
              ),
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Chapter 2545'), findsOneWidget, reason: 'no "0%"');
  });

  test('white text reads on the card whatever colour the cover is', () {
    for (var hue = 0; hue < 360; hue += 10) {
      for (final light in [0.05, 0.5, 0.95]) {
        final cover = HSLColor.fromAHSL(1, hue.toDouble(), 1, light).toColor();
        final fill = readingCardColorFor(cover).computeLuminance();
        expect(1.05 / (fill + 0.05), greaterThan(7), reason: '$hue $light');
      }
    }
  });

  // ── Part A: ContinueSection unopened-box guard ──────────────────────────
  // No Hive box is ever opened here, so Hive.isBoxOpen() is always false.

  group('ContinueSection gating', () {
    setUp(() async {
      await sl.reset();
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    });

    tearDown(() async {
      await sl.reset();
    });

    Future<void> pumpGated(
      WidgetTester tester, {
      required ContentMode mode,
    }) async {
      if (sl.isRegistered<ContentModeCubit>()) {
        sl.unregister<ContentModeCubit>();
      }
      sl.registerSingleton<ContentModeCubit>(_FakeContentModeCubit(mode));
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                ContinueSection(
                  onResume: (_, _) {},
                  onLongPress: (_) {},
                  onSeeAll: () {},
                  onResumeReading: (_) {},
                  onLongPressReading: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('unopened watch-history box renders nothing in anime mode', (
      tester,
    ) async {
      await pumpGated(tester, mode: ContentMode.anime);
      expect(find.text('Continue Watching'), findsNothing);
      expect(find.text('Continue Reading'), findsNothing);
    });

    testWidgets(
      'unopened reading-history box renders nothing in reading mode',
      (tester) async {
        await pumpGated(tester, mode: ContentMode.novel);
        expect(find.text('Continue Watching'), findsNothing);
        expect(find.text('Continue Reading'), findsNothing);
      },
    );
  });

  // ── Part A: ContinueSection's live branch selection ───────────────────────
  // Proves `mode.isReading ? _readingRow() : _watchingRow()` actually picks
  // the right row widget when the box IS open, including local watch history
  // while signed out.
  //
  // Real Hive I/O inside a `testWidgets` body must run through
  // `tester.runAsync()` — without it, `Hive.init`/`openBox` hang
  // indefinitely (reproduced in isolation: a bare `Hive.init` + `openBox`
  // called directly inside a `testWidgets` callback never completes; the
  // identical calls complete instantly either in a plain `test()` or when
  // wrapped in `runAsync`). That's the actual root cause of the hang
  // described in Part A's file-level comment above — not something
  // specific to `ValueListenableBuilder` or this feature's code.

  group("ContinueSection's live branch selection", () {
    setUp(() async {
      await sl.reset();
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
    });

    tearDown(() async {
      await sl.reset();
    });

    testWidgets('signed-out anime mode shows local Continue Watching history', (
      tester,
    ) async {
      late Directory dir;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('continue_section_live');
        Hive.init(dir.path);
        await WatchHistory.init();
        await ReadHistory.init();
      });
      sl.registerSingleton<WatchHistory>(
        WatchHistory(SupabaseService(), () => null),
      );
      sl.registerSingleton<ReadHistory>(
        ReadHistory(SupabaseService(), () => null),
      );
      await tester.runAsync(
        () => sl<WatchHistory>().save(
          HistoryEntry(
            sourceId: 'src',
            showId: 'show1',
            showTitle: 'Anime Show',
            showUrl: '/show1',
            category: 'sub',
            episodeId: 'e1',
            episodeNumber: 1,
            episodeUrl: '/e1',
            position: const Duration(minutes: 1),
            duration: const Duration(minutes: 24),
            updatedAt: 1,
          ),
        ),
      );
      sl.registerSingleton<ContentModeCubit>(
        _FakeContentModeCubit(ContentMode.anime),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CustomScrollView(
              slivers: [
                ContinueSection(
                  onResume: (_, _) {},
                  onLongPress: (_) {},
                  onSeeAll: () {},
                  onResumeReading: (_) {},
                  onLongPressReading: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ContinueWatchingRow), findsOneWidget);
      expect(find.byType(ContinueReadingRow), findsNothing);
      expect(find.text('Continue Watching'), findsOneWidget);

      await tester.runAsync(() async {
        await Hive.deleteFromDisk();
        if (await dir.exists()) await dir.delete(recursive: true);
      });
    });

    testWidgets(
      'signed-out manga and novel modes show their local Continue Reading',
      (tester) async {
        late Directory dir;
        await tester.runAsync(() async {
          dir = await Directory.systemTemp.createTemp('continue_section_live');
          Hive.init(dir.path);
          await WatchHistory.init();
          await ReadHistory.init();
        });
        sl.registerSingleton<WatchHistory>(
          WatchHistory(SupabaseService(), () => null),
        );
        sl.registerSingleton<ReadHistory>(
          ReadHistory(SupabaseService(), () => null),
        );
        final history = sl<ReadHistory>();
        await tester.runAsync(() async {
          await history.save(
            ReadEntry(
              sourceId: 'src',
              showId: 'manga',
              title: 'Manga Title',
              chapterId: 'm1',
              chapterNumber: 1,
              chapterUrl: '/m1',
              pos: 1,
              total: 20,
              updatedMs: 1,
              type: ProviderType.manga,
            ),
          );
          await history.save(
            ReadEntry(
              sourceId: 'src',
              showId: 'novel',
              title: 'Novel Title',
              chapterId: 'n1',
              chapterNumber: 1,
              chapterUrl: '/n1',
              pos: 1,
              total: 20,
              updatedMs: 2,
              type: ProviderType.novel,
            ),
          );
        });
        final modeCubit = _FakeContentModeCubit(ContentMode.manga);
        sl.registerSingleton<ContentModeCubit>(modeCubit);

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: CustomScrollView(
                slivers: [
                  ContinueSection(
                    onResume: (_, _) {},
                    onLongPress: (_) {},
                    onSeeAll: () {},
                    onResumeReading: (_) {},
                    onLongPressReading: (_) {},
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ContinueReadingRow), findsOneWidget);
        expect(find.byType(ContinueWatchingRow), findsNothing);
        expect(find.text('Continue Reading'), findsOneWidget);
        expect(find.text('Manga Title'), findsOneWidget);
        expect(find.text('Novel Title'), findsNothing);

        modeCubit.emit(ContentMode.novel);
        await tester.pumpAndSettle();

        expect(find.text('Manga Title'), findsNothing);
        expect(find.text('Novel Title'), findsOneWidget);

        await tester.runAsync(() async {
          await Hive.deleteFromDisk();
          if (await dir.exists()) await dir.delete(recursive: true);
        });
      },
    );
  });

  // ── Part B: My List mode filter ───────────────────────────────────────────

  group('MyListScreen mode filter', () {
    const animeItem = MediaItem(
      id: 'a1',
      title: 'Anime Show',
      url: '/a1',
      type: ProviderType.anime,
      sourceId: 's',
    );
    const movieItem = MediaItem(
      id: 'm1',
      title: 'Movie Show',
      url: '/m1',
      type: ProviderType.movie,
      sourceId: 's',
    );
    const mangaItem = MediaItem(
      id: 'g1',
      title: 'Manga Title',
      url: '/g1',
      type: ProviderType.manga,
      sourceId: 's',
    );
    const novelItem = MediaItem(
      id: 'n1',
      title: 'Novel Title',
      url: '/n1',
      type: ProviderType.novel,
      sourceId: 's',
    );

    setUp(() async {
      await sl.reset();
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
      sl.registerSingleton<TrackerHub>(TrackerHub(const []));
      sl.registerSingleton<MyListStore>(
        _FakeMyListStore([animeItem, movieItem, mangaItem, novelItem]),
      );
      sl.registerSingleton<ListStatusStore>(_FakeListStatusStore());
      sl.registerSingleton<SeriesGroupStore>(_FakeSeriesGroupStore());
    });

    tearDown(() async {
      await sl.reset();
    });

    testWidgets(
      'anime mode shows anime + movie items and hides manga/novel — the '
      "hard constraint: anime mode's own library view is unchanged",
      (tester) async {
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.anime),
        );

        await tester.pumpWidget(const MaterialApp(home: MyListScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Anime Show'), findsOneWidget);
        expect(find.text('Movie Show'), findsOneWidget);
        expect(find.text('Manga Title'), findsNothing);
        expect(find.text('Novel Title'), findsNothing);
      },
    );

    testWidgets('Shuffle opens a title detail page instead of playback', (
      tester,
    ) async {
      sl.registerSingleton<ContentModeCubit>(
        _FakeContentModeCubit(ContentMode.anime),
      );
      final observer = _RecordingNavigatorObserver();

      await tester.pumpWidget(
        MaterialApp(navigatorObservers: [observer], home: const MyListScreen()),
      );
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.shuffle_rounded), findsNothing);
      expect(find.byType(MenuAnchor), findsOneWidget);
      final menuAnchor = tester.widget<MenuAnchor>(find.byType(MenuAnchor));
      expect(menuAnchor.animated, isTrue);
      expect(tester.getSize(find.byType(MenuAnchor)), const Size(36, 36));
      final headerRow = find
          .ancestor(of: find.byTooltip('More'), matching: find.byType(Row))
          .first;
      expect(tester.getSize(headerRow).height, 36);
      expect(tester.getSize(find.byTooltip('More')), const Size(36, 36));
      expect(tester.getSize(find.byTooltip('Search…')), const Size(36, 36));
      expect(
        tester.widget<Icon>(find.byIcon(Icons.more_vert_rounded)).size,
        tester.widget<Icon>(find.byIcon(Icons.search_rounded)).size,
      );

      final menuStyle = menuAnchor.style;
      expect(
        menuStyle?.backgroundColor?.resolve(const <WidgetState>{}),
        AppColors.surface2,
      );
      expect(
        menuStyle?.surfaceTintColor?.resolve(const <WidgetState>{}),
        Colors.transparent,
      );
      expect(
        menuStyle?.shape?.resolve(const <WidgetState>{}),
        isA<RoundedRectangleBorder>(),
      );
      await tester.tap(find.byIcon(Icons.more_vert_rounded));
      await tester.pumpAndSettle();

      final before = observer.pushed.length;
      // Shuffle, Arrange tabs, Select and the sort options.
      expect(find.byType(MenuItemButton), findsNWidgets(5));
      expect(find.text('Shuffle'), findsOneWidget);
      final shuffleMenuItem = find.ancestor(
        of: find.text('Shuffle'),
        matching: find.byType(MenuItemButton),
      );
      expect(
        tester.widget<MenuItemButton>(shuffleMenuItem).onPressed,
        isNotNull,
      );
      expect(find.text('Sort by'), findsOneWidget);
      expect(find.text('Recently added'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);

      // MenuAnchor dispatches actions post-frame to restore focus first. Call
      // its installed callback directly so this test can inspect the pushed
      // detail route without mounting DetailScreen's unrelated DI graph.
      tester.widget<MenuItemButton>(shuffleMenuItem).onPressed!();

      expect(observer.pushed.length, before + 1);
      expect(observer.pushed.last, isA<PageRouteBuilder<void>>());
    });

    testWidgets(
      'manga mode shows only the manga item, hiding anime/movie/novel',
      (tester) async {
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.manga),
        );

        await tester.pumpWidget(const MaterialApp(home: MyListScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Manga Title'), findsOneWidget);
        expect(find.text('Anime Show'), findsNothing);
        expect(find.text('Movie Show'), findsNothing);
        expect(find.text('Novel Title'), findsNothing);
      },
    );

    testWidgets(
      'novel mode shows only the novel item, hiding anime/movie/manga',
      (tester) async {
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.novel),
        );

        await tester.pumpWidget(const MaterialApp(home: MyListScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Novel Title'), findsOneWidget);
        expect(find.text('Anime Show'), findsNothing);
        expect(find.text('Movie Show'), findsNothing);
        expect(find.text('Manga Title'), findsNothing);
      },
    );
  });

  // ── Part B: My List empty-state wording (Task E2) ─────────────────────────
  // Both of MyListScreen's EmptyStates were watch-centric wording no matter
  // the content mode. `_empty()` (truly nothing in the list, any type) needs
  // a logged-in AuthCubit above it — the mode-filter group above never hits
  // that branch because its fixture list is never actually empty.

  group('MyListScreen empty-state wording', () {
    const authedState = AuthState(
      status: AuthStatus.authenticated,
      user: AuthUser(id: 'u1', name: 'Tester', email: 't@example.com'),
    );

    Widget authed(Widget child) => MaterialApp(
      home: BlocProvider<AuthCubit>.value(
        value: _FakeAuthCubit(authedState),
        child: child,
      ),
    );

    setUp(() async {
      await sl.reset();
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
      sl.registerSingleton<TrackerHub>(TrackerHub(const []));
      sl.registerSingleton<ListStatusStore>(_FakeListStatusStore());
      sl.registerSingleton<SeriesGroupStore>(_FakeSeriesGroupStore());
    });

    tearDown(() async {
      await sl.reset();
    });

    testWidgets(
      'resizing reuses category counts; assignment changes refresh them',
      (tester) async {
        const item = MediaItem(
          id: 'a',
          title: 'Anime',
          url: '/a',
          sourceId: 's',
          type: ProviderType.anime,
        );
        final cats = _CountingCategoryStore();
        sl.registerSingleton<CategoryStore>(cats);
        sl.registerSingleton<MyListStore>(_FakeMyListStore([item]));
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.anime),
        );
        tester.view.physicalSize = const Size(800, 1000);
        addTearDown(tester.view.reset);
        await tester.pumpWidget(authed(const MyListScreen()));
        await tester.pumpAndSettle();
        expect(cats.reads, 1);
        LibraryTab category() => tester
            .widget<LibraryTabs>(find.byType(LibraryTabs))
            .tabs
            .singleWhere((t) => t.id == 'cat:cat');
        expect(category().count, 1);
        tester.view.physicalSize = const Size(820, 1100);
        await tester.pumpAndSettle();
        expect(cats.reads, 1);
        cats.member = false;
        cats.revision.value++;
        await tester.pumpAndSettle();
        expect(category().count, 0);
        expect(cats.reads, 2);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );

    testWidgets('anime mode, list truly empty — unchanged wording, no button '
        '(regression)', (tester) async {
      sl.registerSingleton<MyListStore>(_FakeMyListStore(const []));
      sl.registerSingleton<ContentModeCubit>(
        _FakeContentModeCubit(ContentMode.anime),
      );

      await tester.pumpWidget(authed(const MyListScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Titles you add appear here'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('manga mode, list truly empty — reading-specific wording', (
      tester,
    ) async {
      sl.registerSingleton<MyListStore>(_FakeMyListStore(const []));
      sl.registerSingleton<ContentModeCubit>(
        _FakeContentModeCubit(ContentMode.manga),
      );

      await tester.pumpWidget(authed(const MyListScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Manga you add appear here'), findsOneWidget);
      expect(find.text('Titles you add appear here'), findsNothing);
    });

    testWidgets('novel mode, list truly empty — reading-specific wording', (
      tester,
    ) async {
      sl.registerSingleton<MyListStore>(_FakeMyListStore(const []));
      sl.registerSingleton<ContentModeCubit>(
        _FakeContentModeCubit(ContentMode.novel),
      );

      await tester.pumpWidget(authed(const MyListScreen()));
      await tester.pumpAndSettle();

      expect(find.text('Novels you add appear here'), findsOneWidget);
    });

    testWidgets(
      'anime mode, list has only manga/novel items (filtered to nothing) — '
      'unchanged "Nothing here in this filter" wording (regression)',
      (tester) async {
        const mangaItem = MediaItem(
          id: 'g1',
          title: 'Manga Title',
          url: '/g1',
          type: ProviderType.manga,
          sourceId: 's',
        );
        sl.registerSingleton<MyListStore>(_FakeMyListStore([mangaItem]));
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.anime),
        );

        await tester.pumpWidget(authed(const MyListScreen()));
        await tester.pumpAndSettle();

        expect(find.text('Nothing here in this filter'), findsOneWidget);
      },
    );

    testWidgets(
      'manga mode, list has only an anime item (filtered to nothing) — '
      'reading-specific filtered wording',
      (tester) async {
        const animeItem = MediaItem(
          id: 'a1',
          title: 'Anime Show',
          url: '/a1',
          type: ProviderType.anime,
          sourceId: 's',
        );
        sl.registerSingleton<MyListStore>(_FakeMyListStore([animeItem]));
        sl.registerSingleton<ContentModeCubit>(
          _FakeContentModeCubit(ContentMode.manga),
        );

        await tester.pumpWidget(authed(const MyListScreen()));
        await tester.pumpAndSettle();

        expect(find.text('No manga here in this filter'), findsOneWidget);
      },
    );
  });

  // ── readerFor (final whole-branch review, Finding 2) ──────────────────────
  // _resumeReading used to route every Continue Reading tap straight to
  // NovelReaderScreen, regardless of the entry's actual type — a leftover
  // from before MangaReaderScreen existed. readerFor is the extracted
  // decision the fix routes through; plain object construction, no pump
  // needed (and HomeScreen itself can't be pumped here — see the file
  // header comment).

  group('readerFor routing', () {
    const chapter = Episode(
      id: 'c1',
      title: 'Chapter 1',
      url: '/c1',
      number: 1,
    );

    ReadEntry entryOf(ProviderType type) => ReadEntry(
      sourceId: 'src',
      showId: 'show',
      title: 'Title',
      chapterId: 'c1',
      chapterNumber: 1,
      chapterUrl: '/c1',
      pos: 1,
      total: 20,
      updatedMs: 1,
      type: type,
    );

    test('a manga ReadEntry routes to MangaReaderScreen', () {
      expect(
        readerFor(entryOf(ProviderType.manga), chapter),
        isA<MangaReaderScreen>(),
      );
    });

    test('a novel ReadEntry routes to NovelReaderScreen', () {
      expect(
        readerFor(entryOf(ProviderType.novel), chapter),
        isA<NovelReaderScreen>(),
      );
    });
  });
}
