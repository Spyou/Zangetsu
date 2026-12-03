// Tests for the TV two-pane Detail layout.
//
// DI/BlocProvider setup mirrors root_shell_tv_test.dart: minimal GetIt stubs
// (no Hive, no platform channels) + DetailCubit pre-loaded via a stub
// SourceRepository. DetailScreenTv is part of detail_screen.dart's library,
// so we import detail_screen.dart to access it.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/download/download_manager.dart';
import 'package:watch_app/core/download/download_record.dart';
import 'package:watch_app/core/models/episode.dart';
import 'package:watch_app/core/models/media_detail.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/media_extras.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/models/watch_status.dart';
import 'package:watch_app/core/playback/filler_service.dart';
import 'package:watch_app/core/playback/list_status_store.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/resume_store.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/provider/base_provider.dart';
import 'package:watch_app/core/provider/provider_registry.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/tracker/tracker_hub.dart';
import 'package:watch_app/core/tv/tv_focusable.dart';
import 'package:watch_app/features/detail/cubit/detail_cubit.dart';
import 'package:watch_app/features/detail/detail_screen.dart';
import 'package:watch_app/features/detail/wrong_title_sheet.dart';

// ── Minimal stubs — no Hive, no platform channels ────────────────────────────

/// Stub [SourceRepository] that returns a pre-built [MediaDetail].
class _StubSourceRepository implements SourceRepository {
  _StubSourceRepository(this._detail, {this.loadDub});
  final Future<MediaDetail> Function()? loadDub;
  final MediaDetail _detail;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  List<({String id, String name})> get pickableSources => loadedSources;

  @override
  Future<MediaDetail> detail(
    String url, {
    String category = 'sub',
    String? sourceId,
    void Function(MediaDetail partial)? onPartial,
    bool Function()? abandoned,
  }) async => category == 'dub' && loadDub != null ? loadDub!() : _detail;

  @override
  void prefetch(String url, {String? sourceId}) {}

  @override
  String get sourceId => 'test';

  @override
  bool hasSource(String id) => false;

  @override
  String displayName(String id) => id;

  @override
  List<({String id, String name})> get loadedSources => const [];
}

/// Stub [TitlePrefsStore] — no Hive, always returns null.
class _FakeTitlePrefs extends TitlePrefsStore {
  @override
  String? category(String s, String u) => null;

  @override
  Future<void> setCategory(String s, String u, String c) async {}
}

/// Stub [MyListStore] — empty list, no Hive.
class _FakeMyListStore implements MyListStore {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  bool contains(MediaItem m) => false;

  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
}

/// Stub [ListStatusStore] — no status, no Hive.
class _FakeListStatusStore implements ListStatusStore {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  WatchStatus? statusOf(MediaItem m) => null;

  @override
  final ValueNotifier<int> revision = ValueNotifier<int>(0);
}

/// Stub [ResumeStore] — no saved positions, no Hive.
class _FakeResumeStore implements ResumeStore {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  ResumeMark? get(String sourceId, String showId, String episodeId) => null;
}

/// Resume mark on episode 55 only — for range-chip resume tests.
class _ResumeAtEpisode55Store implements ResumeStore {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  ResumeMark? get(String sourceId, String showId, String episodeId) {
    if (episodeId == 'e55') {
      return ResumeMark(
        position: const Duration(minutes: 10),
        duration: const Duration(minutes: 24),
      );
    }
    return null;
  }
}

/// Stub [ProviderRegistry] — no registered providers.
class _FakeProviderRegistry implements ProviderRegistry {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  ProviderRegistryEntry? entryFor(String sourceId) => null;

  @override
  List<ProviderRegistryEntry> getAll() => const [];
}

/// Stub [CloudStreamManager] — no CS providers.
class _FakeCloudStreamManager extends ChangeNotifier
    implements CloudStreamManager {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  BaseProvider? get(String sourceId) => null;

  @override
  String? repoNameForSourceId(String sourceId) => null;

  @override
  List<CloudStreamProvider> get enabled => const [];
}

/// Stub [DownloadManager] — no downloads, no Hive, no file downloader.
class _FakeDownloadManager extends ChangeNotifier implements DownloadManager {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
  // Added with the on-demand resolver: SourceMatcher now asks whether a JS
  // provider is loaded before searching it. These fakes are already "loaded".
  @override
  Future<bool> ensureSourceLoaded(String sourceId) async => true;

  @override
  DownloadRecord? recordFor(String sourceId, String showId, String episodeId) =>
      null;

  @override
  Future<DownloadRecord?> finishedForEpisode({
    required String sourceId,
    required String showId,
    required String episodeId,
    String? episodeUrl,
    int? malId,
    double? episodeNumber,
  }) async => null;
}

// ── Test data ─────────────────────────────────────────────────────────────────

const _testItem = MediaItem(
  id: 'test-show',
  title: 'Test Anime',
  url: 'http://test/show',
  type: ProviderType.anime,
  sourceId: 'test',
);

const _testDetail = MediaDetail(
  id: 'test-show',
  title: 'Test Anime',
  url: 'http://test/show',
  type: ProviderType.anime,
  sourceId: 'test',
  episodes: [
    Episode(id: 'e1', title: 'Episode 1', url: '/e1', number: 1),
    Episode(id: 'e2', title: 'Episode 2', url: '/e2', number: 2),
    Episode(id: 'e3', title: 'Episode 3', url: '/e3', number: 3),
  ],
);

// Multi-season: episode titles carry "S<n> E<n>" prefix so [seasonsOf] returns
// {1, 2} and the TV season chip row is rendered.
const _testDetailMultiSeason = MediaDetail(
  id: 'ms-show',
  title: 'Multi Season Anime',
  url: 'http://test/ms',
  type: ProviderType.anime,
  sourceId: 'test',
  episodes: [
    Episode(id: 's1e1', title: 'S1 E1 - Pilot', url: '/s1e1', number: 1),
    Episode(id: 's1e2', title: 'S1 E2 - Second', url: '/s1e2', number: 2),
    Episode(id: 's2e1', title: 'S2 E1 - Season Two', url: '/s2e1', number: 1),
  ],
);

// Detail that includes source-supplied relations so [_enrich]'s fallback path
// emits them into state without needing AniList / TMDB.
const _testDetailWithRelations = MediaDetail(
  id: 'rel-show',
  title: 'Relations Anime',
  url: 'http://test/rel',
  type: ProviderType.anime,
  sourceId: 'test',
  episodes: [Episode(id: 'e1', title: 'Episode 1', url: '/e1', number: 1)],
  relations: [
    MediaRelation(title: 'Sequel Anime', relation: 'Sequel'),
    MediaRelation(title: 'Prequel Anime', relation: 'Prequel'),
  ],
);

MediaDetail _longSeasonDetail(int count) => MediaDetail(
  id: 'long-show',
  title: 'Long Season Anime',
  url: 'http://test/long',
  type: ProviderType.anime,
  sourceId: 'test',
  episodes: [
    for (var i = 1; i <= count; i++)
      Episode(
        id: 'e$i',
        title: 'Episode $i',
        url: '/e$i',
        number: i.toDouble(),
      ),
  ],
);

// ── Test ──────────────────────────────────────────────────────────────────────

void main() {
  late DetailCubit cubit;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  setUp(() async {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => '/tmp',
        );

    // Reset GetIt so each test starts clean.
    await sl.reset();

    // Register minimal stubs for every sl<> call that fires during render.
    sl.registerSingleton<AppMode>(const AppMode(isTv: true));
    sl.registerSingleton<MyListStore>(_FakeMyListStore());
    sl.registerSingleton<ListStatusStore>(_FakeListStatusStore());
    sl.registerSingleton<ResumeStore>(_FakeResumeStore());
    sl.registerSingleton<ProviderRegistry>(_FakeProviderRegistry());
    sl.registerSingleton<CloudStreamManager>(_FakeCloudStreamManager());
    sl.registerSingleton<DownloadManager>(_FakeDownloadManager());
    // Build reads TrackerHub (_maybeFetchTrackerProgress / _trackingAvailable).
    // No trackers → anyConnected == false, so both bail before touching the
    // binding store or rendering the Tracking button.
    sl.registerSingleton<TrackerHub>(TrackerHub(const []));

    // Build and pre-load a DetailCubit so the widget renders the success state.
    final fakePrefs = _FakeTitlePrefs();
    cubit = DetailCubit(
      repo: _StubSourceRepository(_testDetail),
      url: _testItem.url,
      sourceId: _testItem.sourceId,
      prefs: fakePrefs,
    );
    await cubit.load();
  });

  tearDown(() async {
    TestWidgetsFlutterBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
    cubit.close();
    await sl.reset();
  });

  testWidgets('Sub / Dub switches the detail episode list', (tester) async {
    await cubit.close();
    final sub = _testDetail.copyWith(subCount: 3, dubCount: 1);
    var dubRequest = Completer<MediaDetail>();
    cubit = DetailCubit(
      repo: _StubSourceRepository(sub, loadDub: () => dubRequest.future),
      url: _testItem.url,
      sourceId: _testItem.sourceId,
      prefs: _FakeTitlePrefs(),
    );
    await cubit.load();
    await tester.pumpWidget(
      BlocProvider<DetailCubit>.value(
        value: cubit,
        child: const MaterialApp(home: DetailScreenTv(item: _testItem)),
      ),
    );
    // The rows below the first screen are built a moment later.
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.byKey(const ValueKey('tv-ep-2')), findsOneWidget);
    final dubChip = find.byKey(const ValueKey('tv-version-1'));
    expect(dubChip, findsOneWidget);
    final chipElement = tester.element(dubChip);
    tester.widget<TvFocusable>(dubChip).onTap();
    await tester.pump();
    expect(tester.element(dubChip), same(chipElement));
    expect(find.byKey(const ValueKey('tv-ep-2')), findsOneWidget);

    dubRequest.completeError(StateError('Dub request failed'));
    await tester.pumpAndSettle();
    expect(cubit.state.category, 'sub');
    expect(find.byKey(const ValueKey('tv-ep-2')), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    dubRequest = Completer<MediaDetail>();
    final retry = cubit.setCategory('dub');
    dubRequest.complete(
      sub.copyWith(
        episodes: const [
          Episode(id: 'd1', title: 'Dub Pilot', url: '/dub1', number: 1),
        ],
      ),
    );
    expect(await retry, isTrue);
    await tester.pumpAndSettle();

    expect(cubit.state.category, 'dub');
    expect(find.text('Dub Pilot'), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-ep-2')), findsNothing);
  });

  testWidgets(
    'DetailScreenTv renders the Play button and episode tiles as TvFocusables',
    (tester) async {
      final prefetches = <String>[];
      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: cubit,
          child: MaterialApp(
            home: DetailScreenTv(
              item: _testItem,
              onPrefetchEpisode: prefetches.add,
            ),
          ),
        ),
      );
      await tester.pump(); // let BlocBuilder resolve
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));
      expect(prefetches, isNotEmpty);
      expect(prefetches, everyElement('/e1'));

      // The title shows in large type while no logo art is known.
      expect(find.text('Test Anime'), findsWidgets);

      // The Play button (keyed 'tv-detail-play') must be present and be a
      // TvFocusable with autofocus: true.
      expect(find.byKey(const ValueKey('tv-detail-play')), findsOneWidget);
      final playFocusable = tester.widget<TvFocusable>(
        find.byKey(const ValueKey('tv-detail-play')),
      );
      expect(playFocusable.autofocus, isTrue);

      // 'Play' text inside the Play button.
      expect(find.text('Play'), findsWidgets);

      // Three episode cards, each a D-pad focusable.
      for (int i = 0; i < 3; i++) {
        final key = ValueKey('tv-ep-$i');
        expect(find.byKey(key), findsOneWidget);
        expect(tester.widget(find.byKey(key)), isA<TvFocusable>());
      }

      // Play, Download, My List, episode search and the 3 episode cards.
      final focusables = tester
          .widgetList<TvFocusable>(find.byType(TvFocusable))
          .toList();
      expect(focusables.length, greaterThanOrEqualTo(7));
    },
  );

  // ── GAP 3: season chips ───────────────────────────────────────────────────

  testWidgets(
    'DetailScreenTv shows TvFocusable season chips for multi-season titles',
    (tester) async {
      final seasonCubit = DetailCubit(
        repo: _StubSourceRepository(_testDetailMultiSeason),
        url: _testDetailMultiSeason.url,
        sourceId: _testDetailMultiSeason.sourceId,
        prefs: _FakeTitlePrefs(),
      );
      await seasonCubit.load();
      addTearDown(seasonCubit.close);

      final multiItem = const MediaItem(
        id: 'ms-show',
        title: 'Multi Season Anime',
        url: 'http://test/ms',
        type: ProviderType.anime,
        sourceId: 'test',
      );

      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: seasonCubit,
          child: MaterialApp(home: DetailScreenTv(item: multiItem)),
        ),
      );
      await tester.pump();
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));

      // Season 1 and Season 2 chips must be present and be TvFocusables.
      expect(find.byKey(const ValueKey('tv-season-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-season-2')), findsOneWidget);

      final chip1 = tester.widget<TvFocusable>(
        find.byKey(const ValueKey('tv-season-1')),
      );
      expect(chip1, isA<TvFocusable>());

      final chip2 = tester.widget<TvFocusable>(
        find.byKey(const ValueKey('tv-season-2')),
      );
      expect(chip2, isA<TvFocusable>());

      // Season 1 episodes are shown by default (3 total but only 2 in S1).
      expect(find.byKey(const ValueKey('tv-ep-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ep-1')), findsOneWidget);
    },
  );

  // ── GAP 1: Relations tab TvFocusable ──────────────────────────────────────

  testWidgets('DetailScreenTv shows related titles as a row of TvFocusables', (
    tester,
  ) async {
    final relCubit = DetailCubit(
      repo: _StubSourceRepository(_testDetailWithRelations),
      url: _testDetailWithRelations.url,
      sourceId: _testDetailWithRelations.sourceId,
      prefs: _FakeTitlePrefs(),
    );
    await relCubit.load();
    addTearDown(relCubit.close);

    // Verify the cubit state has relations populated via _enrich's fallback.
    expect(
      relCubit.state.relations.length,
      2,
      reason:
          '_enrich should emit source-supplied relations for anime '
          'without malId/tmdbId',
    );

    final relItem = const MediaItem(
      id: 'rel-show',
      title: 'Relations Anime',
      url: 'http://test/rel',
      type: ProviderType.anime,
      sourceId: 'test',
    );

    await tester.pumpWidget(
      BlocProvider<DetailCubit>.value(
        value: relCubit,
        child: MaterialApp(home: DetailScreenTv(item: relItem)),
      ),
    );
    await tester.pump();
    // The rows below the first screen are built a moment later.
    await tester.pump(const Duration(milliseconds: 700));

    // Related titles sit behind the Relations pill (the last section pill).
    expect(find.byKey(const ValueKey('tv-rel-0')), findsNothing);
    final pills = find.byWidgetPredicate(
      (w) =>
          w is TvFocusable &&
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('tv-detail-section-'),
    );
    expect(pills, findsWidgets);
    expect(find.text('Relations'), findsOneWidget);
    tester.widget<TvFocusable>(pills.last).onTap();
    await tester.pump();

    // Both relation cards must now be keyed TvFocusables.
    expect(find.byKey(const ValueKey('tv-rel-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-rel-1')), findsOneWidget);

    final rel0 = tester.widget<TvFocusable>(
      find.byKey(const ValueKey('tv-rel-0')),
    );
    expect(rel0, isA<TvFocusable>());

    final rel1 = tester.widget<TvFocusable>(
      find.byKey(const ValueKey('tv-rel-1')),
    );
    expect(rel1, isA<TvFocusable>());
  });

  testWidgets('DetailScreenTv does not show MatchLine for non-zm titles', (
    tester,
  ) async {
    await tester.pumpWidget(
      BlocProvider<DetailCubit>.value(
        value: cubit,
        child: MaterialApp(home: DetailScreenTv(item: _testItem)),
      ),
    );
    await tester.pump();
    // The rows below the first screen are built a moment later.
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.byType(MatchLine), findsNothing);
  });

  // ── Semantics labels (TalkBack) ────────────────────────────────────────

  testWidgets(
    'DetailScreenTv exposes semantics labels for Play/Download/My List and '
    'episode rows — with no duplicate-text nodes',
    (tester) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: cubit,
          child: MaterialApp(home: DetailScreenTv(item: _testItem)),
        ),
      );
      await tester.pump();
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));

      // Play button — autofocused, label is the visible button text ('Play',
      // no watch history in this fixture).
      expect(
        tester.getSemantics(find.byKey(const ValueKey('tv-detail-play'))),
        matchesSemantics(
          label: 'Play',
          isButton: true,
          isFocusable: true,
          isFocused: true,
          hasTapAction: true,
          // Framework-supplied for anything focusable; matchesSemantics fails
          // on any action it wasn't told to expect.
          hasFocusAction: true,
        ),
      );

      // Download / My List buttons.
      expect(
        tester.getSemantics(find.byKey(const ValueKey('tv-detail-download'))),
        matchesSemantics(
          label: 'Download',
          isButton: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      expect(
        tester.getSemantics(find.byKey(const ValueKey('tv-detail-mylist'))),
        matchesSemantics(
          label: 'My List',
          isButton: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );

      // Episode rows announce "N. Title" (or "Episode N" when titleless) —
      // the fixture's episodes are literally titled 'Episode 1'/'2'/'3', and
      // only ONE node in the tree carries each (the shared _EpisodeRow's own
      // heading Text is excluded, so it isn't announced twice).
      for (final label in ['1. Episode 1', '2. Episode 2', '3. Episode 3']) {
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }

      handle.dispose();
    },
  );

  testWidgets(
    'DetailScreenTv season chips expose "Season N" as their semantics label',
    (tester) async {
      final handle = tester.ensureSemantics();
      final seasonCubit = DetailCubit(
        repo: _StubSourceRepository(_testDetailMultiSeason),
        url: _testDetailMultiSeason.url,
        sourceId: _testDetailMultiSeason.sourceId,
        prefs: _FakeTitlePrefs(),
      );
      await seasonCubit.load();
      addTearDown(seasonCubit.close);

      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: seasonCubit,
          child: const MaterialApp(
            home: DetailScreenTv(
              item: MediaItem(
                id: 'ms-show',
                title: 'Multi Season Anime',
                url: 'http://test/ms',
                type: ProviderType.anime,
                sourceId: 'test',
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));

      // Only ONE node carries each season label — the chip's own "Season N"
      // Text is excluded so semanticLabel is the sole announcement.
      expect(find.bySemanticsLabel('Season 1'), findsOneWidget);
      expect(find.bySemanticsLabel('Season 2'), findsOneWidget);

      handle.dispose();
    },
  );

  // ── D-pad: actions ↔ episode cards ───────────────────────────────────────
  //
  // Fire TV / onn falsely report accessibleNavigation: true after the native
  // player, so the D-pad must move the same way with it on or off.

  for (final screenReader in [false, true]) {
    testWidgets(
      'DetailScreenTv: Down from Play reaches the episode cards and Up goes '
      'back to Play (accessibleNavigation: $screenReader)',
      (tester) async {
        await tester.pumpWidget(
          BlocProvider<DetailCubit>.value(
            value: cubit,
            child: MaterialApp(
              home: Builder(
                builder: (context) => MediaQuery(
                  data: MediaQuery.of(
                    context,
                  ).copyWith(accessibleNavigation: screenReader),
                  child: const DetailScreenTv(item: _testItem),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        // The rows below the first screen are built a moment later.
        await tester.pump(const Duration(milliseconds: 700));

        bool focusedIn(String key) {
          final ctx = tester.binding.focusManager.primaryFocus?.context;
          if (ctx == null) return false;
          var found = ctx.widget.key == ValueKey(key);
          ctx.visitAncestorElements((e) {
            if (e.widget.key == ValueKey(key)) found = true;
            return !found;
          });
          return found;
        }

        expect(focusedIn('tv-detail-play'), isTrue);

        // Down: the section pills, then the episode cards under them.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(focusedIn('tv-detail-section-0'), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(focusedIn('tv-ep-0'), isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(focusedIn('tv-detail-section-0'), isTrue);

        // Up from the pills returns to the button focus came from.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(focusedIn('tv-detail-play'), isTrue);
      },
    );
  }

  testWidgets('DetailScreenTv shows FILLER badges from Tenrai and the source', (
    tester,
  ) async {
    FillerService.instance.debugSeedCache(21, {2});
    addTearDown(FillerService.instance.debugClearCache);

    const detail = MediaDetail(
      id: 'filler-show',
      title: 'Filler Anime',
      url: 'http://test/filler',
      type: ProviderType.anime,
      sourceId: 'test',
      malId: 21,
      episodes: [
        Episode(
          id: 'e1',
          title: 'Source filler',
          url: '/e1',
          number: 1,
          filler: true,
        ),
        Episode(id: 'e2', title: 'Filler Ep', url: '/e2', number: 2),
        Episode(id: 'e3', title: 'Canon Again', url: '/e3', number: 3),
      ],
    );
    const item = MediaItem(
      id: 'filler-show',
      title: 'Filler Anime',
      url: 'http://test/filler',
      type: ProviderType.anime,
      sourceId: 'test',
      malId: 21,
    );

    await cubit.close();
    cubit = DetailCubit(
      repo: _StubSourceRepository(detail),
      url: item.url,
      sourceId: item.sourceId,
      prefs: _FakeTitlePrefs(),
    );
    await cubit.load();

    await tester.pumpWidget(
      BlocProvider<DetailCubit>.value(
        value: cubit,
        child: MaterialApp(home: DetailScreenTv(item: item)),
      ),
    );
    await tester.pump();
    // The rows below the first screen are built a moment later.
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(); // let _ensureFiller setState land

    expect(find.text('FILLER'), findsNWidgets(2));
  });

  // ── GAP: episode range chips ─────────────────────────────────────────────

  testWidgets(
    'DetailScreenTv shows range chips and slices episodes for long seasons',
    (tester) async {
      final longCubit = DetailCubit(
        repo: _StubSourceRepository(_longSeasonDetail(60)),
        url: 'http://test/long',
        sourceId: 'test',
        prefs: _FakeTitlePrefs(),
      );
      await longCubit.load();
      addTearDown(longCubit.close);

      const longItem = MediaItem(
        id: 'long-show',
        title: 'Long Season Anime',
        url: 'http://test/long',
        type: ProviderType.anime,
        sourceId: 'test',
      );

      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: longCubit,
          child: const MaterialApp(home: DetailScreenTv(item: longItem)),
        ),
      );
      await tester.pump();
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));

      expect(find.byKey(const ValueKey('tv-range-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-range-1')), findsOneWidget);
      expect(find.text('1–50'), findsOneWidget);
      expect(find.text('51–60'), findsOneWidget);

      expect(find.byKey(const ValueKey('tv-ep-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ep-50')), findsNothing);

      final range1 = tester.widget<TvFocusable>(
        find.byKey(const ValueKey('tv-range-1')),
      );
      range1.onTap();
      await tester.pump();

      expect(find.byKey(const ValueKey('tv-ep-50')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ep-0')), findsNothing);
    },
  );

  testWidgets(
    'DetailScreenTv hides range chips when a season has 50 or fewer episodes',
    (tester) async {
      await tester.pumpWidget(
        BlocProvider<DetailCubit>.value(
          value: cubit,
          child: MaterialApp(home: DetailScreenTv(item: _testItem)),
        ),
      );
      await tester.pump();
      // The rows below the first screen are built a moment later.
      await tester.pump(const Duration(milliseconds: 700));

      expect(find.byKey(const ValueKey('tv-range-0')), findsNothing);
      expect(find.byKey(const ValueKey('tv-ep-0')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ep-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('tv-ep-2')), findsOneWidget);
    },
  );

  testWidgets('DetailScreenTv opens the resume episode range on first build', (
    tester,
  ) async {
    await sl.reset();
    sl.registerSingleton<AppMode>(const AppMode(isTv: true));
    sl.registerSingleton<MyListStore>(_FakeMyListStore());
    sl.registerSingleton<ListStatusStore>(_FakeListStatusStore());
    sl.registerSingleton<ResumeStore>(_ResumeAtEpisode55Store());
    sl.registerSingleton<ProviderRegistry>(_FakeProviderRegistry());
    sl.registerSingleton<CloudStreamManager>(_FakeCloudStreamManager());
    sl.registerSingleton<DownloadManager>(_FakeDownloadManager());
    sl.registerSingleton<TrackerHub>(TrackerHub(const []));

    final resumeCubit = DetailCubit(
      repo: _StubSourceRepository(_longSeasonDetail(60)),
      url: 'http://test/long',
      sourceId: 'test',
      prefs: _FakeTitlePrefs(),
    );
    await resumeCubit.load();
    addTearDown(resumeCubit.close);
    addTearDown(() async => sl.reset());

    const longItem = MediaItem(
      id: 'long-show',
      title: 'Long Season Anime',
      url: 'http://test/long',
      type: ProviderType.anime,
      sourceId: 'test',
    );

    await tester.pumpWidget(
      BlocProvider<DetailCubit>.value(
        value: resumeCubit,
        child: const MaterialApp(home: DetailScreenTv(item: longItem)),
      ),
    );
    await tester.pump();
    // The rows below the first screen are built a moment later.
    await tester.pump(const Duration(milliseconds: 700));

    expect(find.byKey(const ValueKey('tv-ep-54')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-ep-0')), findsNothing);
  });
}
