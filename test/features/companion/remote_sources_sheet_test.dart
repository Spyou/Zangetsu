import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/companion/remote_sources_sheet.dart';

/// A catalogue, two anime sources and a movie source, as the TV sends them.
final _state = <String, dynamic>{
  'searchSource': {
    'id': 'first',
    'name': 'First',
    'on': ['first'],
    'entries': [
      {
        'id': 'meta:anilist',
        'name': 'AniList',
        'subtitle': 'Info & search',
        'kind': 'metadata',
      },
      {'id': 'first', 'name': 'First', 'subtitle': 'English', 'kind': 'anime'},
      {
        'id': 'second',
        'name': 'Second',
        'subtitle': 'Japanese',
        'kind': 'anime',
      },
      {
        'id': 'films',
        'name': 'Films',
        'subtitle': 'Movies & TV',
        'kind': 'movies',
      },
    ],
  },
};

void main() {
  test('reads the cards and the on set from the TV state', () {
    expect(remoteSourceEntries(_state)!.map((e) => e.id), [
      'meta:anilist',
      'first',
      'second',
      'films',
    ]);
    expect(remoteSourcesOn(_state), {'first'});
    expect(remoteSourceEntries({}), isNull);
  });

  testWidgets('several picks go to the TV once, on Done', (tester) async {
    final sent = <Set<String>>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RemoteSourcesSheet(
            entries: remoteSourceEntries(_state)!,
            initialOn: remoteSourcesOn(_state),
            send: (ids) async {
              sent.add(ids);
              return {'ok': true};
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('remote-source-meta:anilist')));
    await tester.tap(find.byKey(const ValueKey('remote-source-films')));
    await tester.pump();
    expect(sent, isEmpty);
    await tester.tap(find.byKey(const ValueKey('remote-sources-done')));
    await tester.pump();
    expect(sent, [
      {'first', 'meta:anilist', 'films'},
    ]);
  });

  testWidgets('the chips and find box narrow the list', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RemoteSourcesSheet(
            entries: remoteSourceEntries(_state)!,
            initialOn: remoteSourcesOn(_state),
            send: (_) async => {'ok': true},
          ),
        ),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('remote-sources-filter-movies')),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-source-films')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-source-first')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('remote-sources-filter-all')));
    await tester.enterText(
      find.byKey(const ValueKey('remote-sources-find')),
      'sec',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('remote-source-second')), findsOneWidget);
    expect(find.byKey(const ValueKey('remote-source-first')), findsNothing);
  });
}
