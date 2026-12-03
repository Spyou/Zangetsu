import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/home/tv_search/tv_sources_page.dart';

/// A catalogue provider, two anime sources and a movie source.
const _entries = [
  TvSourceEntry(
    id: 'meta:anilist',
    name: 'AniList',
    subtitle: 'Info & search',
    kind: TvSourceKind.metadata,
  ),
  TvSourceEntry(
    id: 'first',
    name: 'First',
    subtitle: 'English',
    kind: TvSourceKind.anime,
  ),
  TvSourceEntry(
    id: 'second',
    name: 'Second',
    subtitle: 'Japanese',
    kind: TvSourceKind.anime,
  ),
  TvSourceEntry(
    id: 'films',
    name: 'Films',
    subtitle: 'Movies & TV',
    kind: TvSourceKind.movies,
  ),
];

/// Holds what the page handed back when it closed.
class _Result {
  Set<String>? value;
  bool closed = false;
}

/// Opens the Sources page on a 1280x720 TV with [initialOn] turned on.
Future<_Result> _open(WidgetTester tester, Set<String> initialOn) async {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final result = _Result();
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result.value = await showTvSourcesPage(
              context,
              entries: _entries,
              initialOn: initialOn,
            );
            result.closed = true;
          },
          child: const Text('open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return result;
}

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows every card, the filter chips, find box and Done', (
    tester,
  ) async {
    await _open(tester, {'first'});
    for (final e in _entries) {
      expect(find.byKey(ValueKey('tv-source-${e.id}')), findsOneWidget);
    }
    for (final f in ['all', 'on', 'anime', 'movies']) {
      expect(find.byKey(ValueKey('tv-sources-filter-$f')), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('tv-sources-find')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-sources-all-off')), findsOneWidget);
    expect(find.text('Turned on · 1'), findsOneWidget);
    expect(find.text('More sources · 3'), findsOneWidget);
  });

  testWidgets('Done with nothing changed hands back null', (tester) async {
    final result = await _open(tester, {'first'});
    await _tap(tester, 'tv-sources-done');
    expect(result.closed, isTrue);
    expect(result.value, isNull);
  });

  testWidgets('several sources can be on together', (tester) async {
    final result = await _open(tester, {'first'});
    await _tap(tester, 'tv-source-second');
    await _tap(tester, 'tv-source-films');
    await _tap(tester, 'tv-sources-done');
    expect(result.value, {'first', 'second', 'films'});
  });

  testWidgets('a catalogue provider can be on with sources', (tester) async {
    final result = await _open(tester, {'first'});
    await _tap(tester, 'tv-source-meta:anilist');
    await _tap(tester, 'tv-source-films');
    await _tap(tester, 'tv-sources-done');
    expect(result.value, {'meta:anilist', 'first', 'films'});
  });

  testWidgets('tapping an on card turns it off', (tester) async {
    final result = await _open(tester, {'meta:anilist', 'first'});
    await _tap(tester, 'tv-source-meta:anilist');
    await _tap(tester, 'tv-sources-done');
    expect(result.value, {'first'});
  });

  testWidgets('Turn all off empties the set', (tester) async {
    final result = await _open(tester, {'first', 'second'});
    await _tap(tester, 'tv-sources-all-off');
    await _tap(tester, 'tv-sources-done');
    expect(result.value, isEmpty);
  });

  testWidgets('Back keeps the toggles, like Done', (tester) async {
    final result = await _open(tester, {'first'});
    await _tap(tester, 'tv-source-second');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(result.closed, isTrue);
    expect(result.value, {'first', 'second'});
  });

  testWidgets('filter chips narrow the cards by kind and by on', (
    tester,
  ) async {
    await _open(tester, {'first'});

    await _tap(tester, 'tv-sources-filter-anime');
    expect(find.byKey(const ValueKey('tv-source-first')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-source-second')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-source-films')), findsNothing);
    expect(find.byKey(const ValueKey('tv-source-meta:anilist')), findsNothing);

    await _tap(tester, 'tv-sources-filter-movies');
    expect(find.byKey(const ValueKey('tv-source-films')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-source-first')), findsNothing);

    await _tap(tester, 'tv-sources-filter-on');
    expect(find.byKey(const ValueKey('tv-source-first')), findsOneWidget);
    expect(find.byKey(const ValueKey('tv-source-second')), findsNothing);
    expect(find.byKey(const ValueKey('tv-source-films')), findsNothing);

    await _tap(tester, 'tv-sources-filter-all');
    for (final e in _entries) {
      expect(find.byKey(ValueKey('tv-source-${e.id}')), findsOneWidget);
    }
  });

  testWidgets('a toggled card stays in place until the filter changes', (
    tester,
  ) async {
    await _open(tester, {'first'});
    // Centres, since a focused card grows slightly around its centre.
    final before = tester.getCenter(
      find.byKey(const ValueKey('tv-source-second')),
    );
    await _tap(tester, 'tv-source-second');
    expect(
      tester.getCenter(find.byKey(const ValueKey('tv-source-second'))),
      before,
    );
    expect(find.text('Turned on · 1'), findsOneWidget);

    await _tap(tester, 'tv-sources-filter-on');
    expect(find.text('Turned on · 2'), findsOneWidget);
  });
}
