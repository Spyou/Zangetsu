import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/mode/content_mode_cubit.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/watch_status.dart';
import 'package:watch_app/core/playback/list_status_store.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/series_groups.dart';
import 'package:watch_app/core/stremio/stremio_library_badge.dart';
import 'package:watch_app/core/tracker/tracker.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/core/tv/tv_focusable.dart';
import 'package:watch_app/core/ui/tracker_badge.dart';
import 'package:watch_app/features/home/cubit/my_list_cubit.dart';
import 'package:watch_app/features/home/cubit/tracker_list_cubit.dart';
import 'package:watch_app/features/home/my_list_screen_tv.dart';
import 'package:watch_app/features/home/my_list_tv_panel.dart';
import 'package:watch_app/features/home/tv_search/tv_glass_pill.dart';
import 'package:watch_app/core/tv/tv_poster_tile.dart';

// ── Minimal fakes ─────────────────────────────────────────────────────────────

/// Stub [MyListStore]: returns a fixed list of [MediaItem]s with no Hive or
/// Appwrite dependency. Only [all] and [revision] are called by [MyListCubit].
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

/// Stub [ListStatusStore]: returns null status for every item (no Hive needed).
/// Only [statusOf] and [revision] are called by [MyListCubit].
class _FakeListStatusStore implements ListStatusStore {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  @override
  WatchStatus? statusOf(MediaItem m) => null;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// No groups: every entry passes through [MyListCubit] unchanged — this
/// screen's tests don't exercise series grouping.
class _FakeSeriesGroupStore implements SeriesGroupStore {
  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  @override
  List<SeriesGroup> all() => const [];

  @override
  SeriesGroup? groupOf(String key) => null;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _FakeContentModeCubit extends Cubit<ContentMode>
    implements ContentModeCubit {
  _FakeContentModeCubit(super.initial);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Connected (or not) tracker stub for the TV source chips + fetch path.
class _FakeTracker extends ChangeNotifier implements Tracker {
  _FakeTracker({
    required this.name,
    this.connected = false,
    this.list = const [],
    this.supportsReading = true,
  });

  final String name;
  final bool connected;
  final List<TrackerListItem> list;

  @override
  final bool supportsReading;

  @override
  String get displayName => name;

  @override
  bool get isConnected => connected;

  @override
  String? get viewerName => connected ? 'viewer' : null;

  @override
  String? get viewerAvatar => null;

  @override
  bool get autoSync => true;

  @override
  set autoSync(bool value) {}

  @override
  Future<bool> connect() async => true;

  @override
  Future<void> disconnect() async {}

  @override
  Future<List<TrackerListItem>> fetchList() async => list;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Lets tests emit an arbitrary [TrackerListState] without going through fetch.
class _SeededTrackerListCubit extends TrackerListCubit {
  void seed(TrackerListState state) => emit(state);
}

// ── Helpers ───────────────────────────────────────────────────────────────────

MyListCubit _makeCubit(List<MediaItem> items) => MyListCubit(
  _FakeMyListStore(items),
  _FakeListStatusStore(),
  _FakeSeriesGroupStore(),
);

/// [title] on a poster in the grid, not in the backdrop's info block.
Finder _inGrid(String title) =>
    find.descendant(of: find.byType(GridView), matching: find.text(title));

/// The focus wrapper of the first poster in the grid.
TvFocusable _firstPoster(WidgetTester tester) => tester.widget<TvFocusable>(
  find
      .descendant(
        of: find.byType(TvPosterTile),
        matching: find.byType(TvFocusable),
      )
      .first,
);

Widget _pumpTree({
  required MyListCubit myList,
  required TrackerListCubit trackerList,
  List<NavigatorObserver> navigatorObservers = const [],
}) {
  return MultiBlocProvider(
    providers: [
      BlocProvider<MyListCubit>.value(value: myList),
      BlocProvider<TrackerListCubit>.value(value: trackerList),
    ],
    child: MaterialApp(
      navigatorObservers: navigatorObservers,
      home: const MyListScreenTv(),
    ),
  );
}

class _RecordingNavigatorObserver extends NavigatorObserver {
  final List<Route<dynamic>> pushed = [];

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed.add(route);
  }
}

Future<void> _registerHub(List<Tracker> trackers) async {
  if (sl.isRegistered<TrackerHub>()) await sl.unregister<TrackerHub>();
  if (sl.isRegistered<ContentModeCubit>()) {
    await sl.unregister<ContentModeCubit>();
  }
  sl.registerSingleton<TrackerHub>(TrackerHub(trackers));
  sl.registerSingleton<ContentModeCubit>(
    _FakeContentModeCubit(ContentMode.anime),
  );
}

// ── Tests ─────────────────────────────────────────────────────────────────────

void main() {
  const item1 = MediaItem(
    id: '1',
    title: 'Attack on Titan',
    url: '/aot',
    type: ProviderType.anime,
    sourceId: 'test',
  );
  const item2 = MediaItem(
    id: '2',
    title: 'Demon Slayer',
    url: '/ds',
    type: ProviderType.anime,
    sourceId: 'test',
  );
  const trackerItem = MediaItem(
    id: 'al-99',
    title: 'Jujutsu Kaisen',
    url: '',
    type: ProviderType.anime,
    sourceId: '',
    anilistId: 99,
  );

  setUp(() async {
    await sl.reset();
  });

  tearDown(() async {
    await sl.reset();
  });

  testWidgets('only saved Stremio titles show the source icon', (tester) async {
    await _registerHub([]);
    final cubit = _makeCubit([
      item1,
      const MediaItem(
        id: 'movie:tt123',
        title: 'Stremio movie',
        url: 'stremio://ref',
        type: ProviderType.movie,
        sourceId: 'stremio',
      ),
    ]);
    final tracker = TrackerListCubit();
    addTearDown(cubit.close);
    addTearDown(tracker.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tracker));
    await tester.pumpAndSettle();

    expect(find.byType(StremioLibraryBadge), findsOneWidget);
    expect(_inGrid(item1.title), findsOneWidget);
    expect(_inGrid('Stremio movie'), findsOneWidget);
  });

  testWidgets(
    'MyListScreenTv renders poster cards and first card has autofocus',
    (tester) async {
      // No connected trackers → chip row hidden → first poster autofocuses.
      await _registerHub([_FakeTracker(name: 'AniList', connected: false)]);

      final cubit = _makeCubit([item1, item2]);
      final tlCubit = TrackerListCubit();
      addTearDown(cubit.close);
      addTearDown(tlCubit.close);

      await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
      await tester.pumpAndSettle();

      expect(_inGrid('Attack on Titan'), findsOneWidget);
      expect(_inGrid('Demon Slayer'), findsOneWidget);
      // The backdrop's info block shows one title (the first poster), and
      // no remote hints are drawn.
      Finder inInfo(String text) => find.descendant(
        of: find.byType(MyListTvStageInfo),
        matching: find.text(text),
      );
      expect(
        inInfo('Attack on Titan').evaluate().length +
            inInfo('Demon Slayer').evaluate().length,
        1,
      );
      expect(find.text('Open show'), findsNothing);
      // No tracker chips when nothing is connected.
      expect(find.text('AniList'), findsNothing);
      expect(find.text('All'), findsOneWidget);

      final focusables = tester
          .widgetList<TvFocusable>(find.byType(TvFocusable))
          .toList();
      expect(focusables.length, greaterThanOrEqualTo(2));
      // The first poster takes focus; the chips do not.
      expect(focusables.first.autofocus, isFalse);
      expect(_firstPoster(tester).autofocus, isTrue);
      expect(focusables.any((f) => f.onLongPress != null), isTrue);
    },
  );

  testWidgets('MyListScreenTv shows empty state when cubit emits no entries', (
    tester,
  ) async {
    await _registerHub(const []);

    final cubit = _makeCubit([]);
    final tlCubit = TrackerListCubit();
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    await tester.pumpAndSettle();

    expect(find.text('Titles you add appear here'), findsOneWidget);
    expect(find.byType(TvFocusable), findsNothing);
  });

  testWidgets(
    'connected tracker shows a source chip; selecting it shows tracker titles',
    (tester) async {
      final anilist = _FakeTracker(
        name: 'AniList',
        connected: true,
        list: [
          const TrackerListItem(
            item: trackerItem,
            status: WatchStatus.watching,
          ),
        ],
      );
      await _registerHub([anilist]);

      final cubit = _makeCubit([item1]);
      final tlCubit = TrackerListCubit();
      addTearDown(cubit.close);
      addTearDown(tlCubit.close);

      await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
      await tester.pumpAndSettle();

      // Chips for My List + AniList; local title still showing.
      expect(find.text('My List'), findsWidgets);
      expect(find.text('AniList'), findsOneWidget);
      expect(_inGrid('Attack on Titan'), findsOneWidget);
      expect(find.text('Jujutsu Kaisen'), findsNothing);

      // The first poster takes focus, not the My List chip.
      final focusables = tester
          .widgetList<TvFocusable>(find.byType(TvFocusable))
          .toList();
      // The first poster takes focus; the chips do not.
      expect(focusables.first.autofocus, isFalse);
      expect(_firstPoster(tester).autofocus, isTrue);

      await tester.tap(find.text('AniList'));
      await tester.pumpAndSettle();

      expect(_inGrid('Jujutsu Kaisen'), findsOneWidget);
      expect(find.text('Attack on Titan'), findsNothing);
    },
  );

  testWidgets('private tracker entries show a lock badge', (tester) async {
    final anilist = _FakeTracker(name: 'AniList', connected: true);
    await _registerHub([anilist]);
    final cubit = _makeCubit([]);
    final tlCubit = _SeededTrackerListCubit()
      ..seed(
        TrackerListState(
          source: TrackerSource(anilist),
          status: TrackerListStatus.ready,
          entries: [
            const MyListEntry(
              trackerItem,
              WatchStatus.planning,
              isPrivate: true,
            ),
          ],
        ),
      );
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);
    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    await tester.pumpAndSettle();
    expect(find.byType(PrivateTrackerBadge), findsOneWidget);
  });

  testWidgets('Shuffle on a tracker list opens its title details', (
    tester,
  ) async {
    final anilist = _FakeTracker(name: 'AniList', connected: true);
    await _registerHub([anilist]);

    final cubit = _makeCubit([item1]);
    final tlCubit = _SeededTrackerListCubit()
      ..seed(
        TrackerListState(
          source: TrackerSource(anilist),
          status: TrackerListStatus.ready,
          entries: [const MyListEntry(trackerItem, WatchStatus.planning)],
        ),
      );
    final observer = _RecordingNavigatorObserver();
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(
      _pumpTree(
        myList: cubit,
        trackerList: tlCubit,
        navigatorObservers: [observer],
      ),
    );
    await tester.pumpAndSettle();

    expect(_inGrid('Jujutsu Kaisen'), findsOneWidget);
    final before = observer.pushed.length;
    await tester.tap(find.text('Shuffle'));

    expect(observer.pushed.length, before + 1);
    expect(observer.pushed.last, isA<PageRouteBuilder<void>>());
  });

  testWidgets('tracker loading state shows a progress indicator', (
    tester,
  ) async {
    final anilist = _FakeTracker(name: 'AniList', connected: true);
    await _registerHub([anilist]);

    final cubit = _makeCubit([item1]);
    final tlCubit = _SeededTrackerListCubit()
      ..seed(
        TrackerListState(
          source: TrackerSource(anilist),
          status: TrackerListStatus.loading,
        ),
      );
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    // One frame only — pumpAndSettle never completes on an indeterminate
    // CircularProgressIndicator.
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('tracker empty and error states show dedicated copy', (
    tester,
  ) async {
    final anilist = _FakeTracker(name: 'AniList', connected: true);
    await _registerHub([anilist]);

    final cubit = _makeCubit([item1]);
    final tlCubit = _SeededTrackerListCubit()
      ..seed(
        TrackerListState(
          source: TrackerSource(anilist),
          status: TrackerListStatus.ready,
          entries: const [],
        ),
      );
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    await tester.pumpAndSettle();
    expect(find.text('No titles in this list'), findsOneWidget);

    tlCubit.seed(
      TrackerListState(
        source: TrackerSource(anilist),
        status: TrackerListStatus.error,
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text('Couldn’t load — try again from Settings'),
      findsOneWidget,
    );
  });

  testWidgets('MAL chip uses short label', (tester) async {
    await _registerHub([_FakeTracker(name: 'MyAnimeList', connected: true)]);

    final cubit = _makeCubit([item1]);
    final tlCubit = TrackerListCubit();
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    await tester.pumpAndSettle();

    expect(find.text('MAL'), findsOneWidget);
    expect(find.text('MyAnimeList'), findsNothing);
  });

  testWidgets('AniList chips filter by status and sort highest score first', (
    tester,
  ) async {
    const low = MediaItem(
      id: 'low',
      title: 'Low Score',
      url: '/low',
      type: ProviderType.anime,
      sourceId: 'test',
    );
    const high = MediaItem(
      id: 'high',
      title: 'High Score',
      url: '/high',
      type: ProviderType.anime,
      sourceId: 'test',
    );
    final anilist = _FakeTracker(
      name: 'AniList',
      connected: true,
      list: [
        const TrackerListItem(
          item: low,
          status: WatchStatus.watching,
          score: 4,
        ),
        const TrackerListItem(
          item: high,
          status: WatchStatus.completed,
          score: 9,
        ),
      ],
    );
    await _registerHub([anilist]);

    final cubit = _makeCubit([]);
    final tlCubit = TrackerListCubit();
    addTearDown(cubit.close);
    addTearDown(tlCubit.close);

    await tester.pumpWidget(_pumpTree(myList: cubit, trackerList: tlCubit));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AniList'));
    await tester.pumpAndSettle();

    expect(find.widgetWithText(TvGlassPill, 'Watching'), findsOneWidget);
    expect(find.widgetWithText(TvGlassPill, 'Completed'), findsOneWidget);
    expect(find.text('Score · High → Low'), findsOneWidget);

    // Score desc: completed (9) before watching (4).
    final titles = tester
        .widgetList<Text>(find.byType(Text))
        .map((t) => t.data)
        .whereType<String>()
        .toList();
    expect(titles.indexOf('High Score'), lessThan(titles.indexOf('Low Score')));

    await tester.tap(find.widgetWithText(TvGlassPill, 'Completed'));
    await tester.pumpAndSettle();
    expect(_inGrid('High Score'), findsOneWidget);
    expect(find.text('Low Score'), findsNothing);
  });
}
