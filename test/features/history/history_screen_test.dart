import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/my_list.dart';
import 'package:watch_app/core/playback/watch_history.dart';
import 'package:watch_app/core/reading/read_history.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/core/theme/app_colors.dart';
import 'package:watch_app/core/ui/dock_visibility.dart';
import 'package:watch_app/features/history/history_screen.dart';
import 'package:watch_app/l10n/l10n.dart';

class _Watch implements WatchHistory {
  _Watch(this.entries);
  final List<HistoryEntry> entries;

  /// Turned up by the last cloud page; the ones before it bring nothing new.
  List<HistoryEntry> older = [];
  var pages = 0;

  @override
  List<HistoryEntry> all() =>
      [...entries]..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  bool hasMoreCloudPages({String? forProfileId}) => older.isNotEmpty;

  @override
  Future<bool> loadMoreFromCloud({String? forProfileId}) async {
    if (++pages < 3) return true;
    entries.addAll(older);
    older = [];
    return false;
  }

  @override
  Future<void> clearAll() async {
    entries.clear();
    older = [];
  }

  @override
  Future<void> remove(String sourceId, String showId) async {
    entries.removeWhere((e) => e.showId == showId);
    await cloud?.future;
  }

  /// Holds the cloud half of a removal, like a slow connection.
  Completer<void>? cloud;

  @override
  Future<void> restore(HistoryEntry e) async => entries.add(e);

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Read implements ReadHistory {
  _Read(this.entries);
  final List<ReadEntry> entries;

  @override
  List<ReadEntry> all() => entries;

  @override
  bool hasMoreCloudPages(ProviderType type, {String? forProfileId}) => false;

  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _Repo implements CatalogueRepository {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _List implements MyListStore {
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final _now = DateTime.now().millisecondsSinceEpoch;

HistoryEntry _show(String title, {int ago = 0, int at = 10}) => HistoryEntry(
  sourceId: 's',
  showId: title,
  showTitle: title,
  showUrl: '/$title',
  category: 'sub',
  episodeId: 'e',
  episodeNumber: 2,
  episodeUrl: '/e',
  position: Duration(minutes: at),
  duration: const Duration(minutes: 24),
  updatedAt: _now - ago,
);

ReadEntry _book(String title, ProviderType type, int pos, int total) =>
    ReadEntry(
      sourceId: 's',
      showId: title,
      title: title,
      chapterId: 'c',
      chapterNumber: 98,
      chapterUrl: '/c',
      pos: pos,
      total: total,
      updatedMs: _now,
      type: type,
    );

Future<_Watch> _open(
  WidgetTester t, {
  bool tv = false,
  List<HistoryEntry> older = const [],
}) async {
  final watch = _Watch([
    _show('Alpha'),
    _show('Beta', ago: 1),
    _show('Gamma', ago: 2, at: 24),
  ])..older = [...older];
  sl
    ..registerSingleton<AppMode>(AppMode(isTv: tv))
    ..registerSingleton<WatchHistory>(watch)
    ..registerSingleton<ReadHistory>(
      _Read([
        _book('Manga one', ProviderType.manga, 11, 40),
        _book('Novel one', ProviderType.novel, 300, 1000),
      ]),
    )
    ..registerSingleton<CatalogueRepository>(_Repo())
    ..registerSingleton<MyListStore>(_List());
  t.view
    ..physicalSize = const Size(400, 900)
    ..devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const HistoryScreen(),
    ),
  );
  await t.pumpAndSettle();
  return watch;
}

void main() {
  setUp(() => sl.reset());
  tearDown(() async {
    await sl.reset();
    shellBackIntercepted.value = false;
  });

  testWidgets('a row says the episode and what is left', (t) async {
    await _open(t);
    expect(find.text('Episode 2  ·  14m left'), findsNWidgets(2));
    expect(find.text('Episode 2  ·  Finished'), findsOneWidget);
    // The progress line: on the two unfinished ones, and tall enough to see.
    final line = find.byWidgetPredicate(
      (w) => w is ColoredBox && w.color == AppColors.accent,
    );
    final heights = [for (final e in line.evaluate()) e.size!.height];
    expect(heights.where((h) => h == 3), hasLength(2));
    await t.tap(find.text('Manga'));
    await t.pumpAndSettle();
    expect(find.textContaining('Page 12 of 40'), findsOneWidget);
    await t.tap(find.text('Novel'));
    await t.pumpAndSettle();
    expect(find.textContaining('30% read'), findsOneWidget);
  });

  testWidgets('selected titles go together and Undo brings them back', (
    t,
  ) async {
    final watch = await _open(t);
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    expect(shellBackIntercepted.value, isTrue);
    await t.tap(find.text('Alpha'));
    await t.tap(find.text('Gamma'));
    await t.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);
    await t.tap(find.byIcon(Icons.delete_outline_rounded));
    await t.pumpAndSettle();
    expect(find.text('Alpha'), findsNothing);
    expect(watch.entries.map((e) => e.showTitle), ['Beta']);
    expect(find.text('Removed 2 titles'), findsOneWidget);
    expect(shellBackIntercepted.value, isFalse);

    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(watch.all().map((e) => e.showTitle), ['Alpha', 'Beta', 'Gamma']);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Gamma'), findsOneWidget);
  });

  testWidgets('Undo shows at once on a slow connection', (t) async {
    final watch = await _open(t);
    watch.cloud = Completer<void>();
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('Beta'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.delete_outline_rounded));
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsNothing);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    watch.cloud!.complete();
    await t.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
    expect(watch.all().map((e) => e.showTitle), ['Alpha', 'Beta', 'Gamma']);
  });

  testWidgets('the Undo message goes away by itself', (t) async {
    await _open(t);
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    expect(find.text('3 selected'), findsOneWidget);
    await t.tap(find.byIcon(Icons.delete_outline_rounded));
    await t.pumpAndSettle();
    expect(find.text('Undo'), findsOneWidget);
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(find.text('Undo'), findsNothing);
  });

  testWidgets('deleting everything also takes what is still in the cloud', (
    t,
  ) async {
    final watch = await _open(t, older: [_show('Old one', ago: 900000000)]);
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('Select all'));
    await t.pumpAndSettle();
    await t.tap(find.byIcon(Icons.delete_outline_rounded));
    await t.pumpAndSettle();
    expect(watch.entries, hasLength(3), reason: 'it asks first');
    await t.tap(find.text('Clear all'));
    await t.pumpAndSettle();
    expect(watch.entries, isEmpty);
    expect(watch.older, isEmpty);
    expect(find.textContaining('selected'), findsNothing);
  });

  testWidgets('Back leaves select mode, and so does another tab', (t) async {
    await _open(t);
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.textContaining('selected'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);
    await t.tap(find.byIcon(Icons.checklist_rounded));
    await t.pumpAndSettle();
    await t.tap(find.text('Manga'));
    await t.pumpAndSettle();
    expect(find.textContaining('selected'), findsNothing);
    expect(shellBackIntercepted.value, isFalse);
  });

  testWidgets('search also looks through what is still in the cloud', (
    t,
  ) async {
    final watch = await _open(t, older: [_show('Old one', ago: 900000000)]);
    await t.tap(find.byIcon(Icons.search_rounded));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'OLD');
    await t.pumpAndSettle();
    expect(find.text('Old one'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    expect(watch.pages, 3);
    await t.enterText(find.byType(TextField), 'zzz');
    await t.pumpAndSettle();
    expect(find.text('No results'), findsOneWidget);
  });

  testWidgets('TV keeps its plain rows', (t) async {
    await _open(t, tv: true);
    expect(find.byIcon(Icons.close_rounded), findsNWidgets(3));
    expect(find.byTooltip('Clear all'), findsOneWidget);
    expect(find.byIcon(Icons.more_vert_rounded), findsNothing);
    expect(find.byIcon(Icons.checklist_rounded), findsNothing);
  });

  test('a season is looked up by its show', () {
    expect(historyPictureTitle('Show: Season 2 - Arise'), 'Show');
    expect(historyPictureTitle('Show 2nd Season'), 'Show');
    expect(historyPictureTitle('Show Part 2 (Dub)'), 'Show');
    expect(
      historyPictureTitle('Re:ZERO -Starting Life-'),
      'Re:ZERO -Starting Life-',
    );
    expect(historyPictureTitle('Season 1'), 'Season 1');
  });
}
