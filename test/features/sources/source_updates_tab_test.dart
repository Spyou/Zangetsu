import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/sources/sources_ui.dart';
import 'package:watch_app/l10n/l10n.dart';

void main() {
  testWidgets('a tab button grows with the tab and is not flashed in passing', (
    tester,
  ) async {
    final tabs = TabController(length: 3, vsync: tester);
    addTearDown(tabs.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: SourcesTabReveal(
          controller: tabs,
          tabs: const {1},
          child: const Text('button'),
        ),
      ),
    );
    double scale() => tester
        .widget<Transform>(
          find.ancestor(
            of: find.text('button'),
            matching: find.byType(Transform),
          ),
        )
        .transform
        .storage[0];

    expect(find.text('button'), findsNothing);
    tabs.animateTo(2);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      expect(find.text('button'), findsNothing);
    }
    tabs.animateTo(1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(scale(), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(scale(), 1);
  });

  Widget host(List<SourceUpdateItem> items) => MaterialApp(
    home: Scaffold(body: SourceUpdatesTab(items: items)),
  );

  testWidgets('it follows the app language', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('de'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SourceUpdatesTab(
            flat: true,
            items: [
              for (final id in ['a', 'b'])
                SourceUpdateItem(
                  id: id,
                  name: id,
                  detail: '',
                  group: '',
                  apply: () async {},
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Alle aktualisieren'), findsOneWidget);
    expect(find.text('2 Aktualisierungen'), findsOneWidget);
    expect(find.text('Update all'), findsNothing);
  });

  test('a count reads right for one and for many', () {
    final de = lookupAppLocalizations(const Locale('de'));
    expect(de.srcSourcesUpdated(1), '1 Quelle aktualisiert');
    expect(de.srcSourcesUpdated(3), '3 Quellen aktualisiert');
    final ar = lookupAppLocalizations(const Locale('ar'));
    expect(ar.srcSourcesUpdated(1), contains('1'));
  });

  testWidgets('nothing outdated says so', (tester) async {
    await tester.pumpWidget(host(const []));
    expect(find.text('Everything is up to date'), findsOneWidget);
  });

  testWidgets('a row shows the change and Update runs its apply', (
    tester,
  ) async {
    var applied = 0;
    await tester.pumpWidget(
      host([
        SourceUpdateItem(
          id: 'a',
          name: 'Alpha',
          detail: 'v1 → v2',
          group: 'repo',
          apply: () async => applied++,
        ),
      ]),
    );
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('v1 → v2 • repo'), findsOneWidget);
    await tester.tap(find.text('Update'));
    await tester.pump();
    expect(applied, 1);
  });

  testWidgets('a failing update reports it instead of crashing', (
    tester,
  ) async {
    await tester.pumpWidget(
      host([
        SourceUpdateItem(
          id: 'a',
          name: 'Alpha',
          detail: 'v1 → v2',
          apply: () async => throw Exception('boom'),
        ),
      ]),
    );
    await tester.tap(find.text('Update'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining("Couldn't update Alpha"), findsOneWidget);
  });

  testWidgets('Update all runs every update, past one that fails', (
    tester,
  ) async {
    final ran = <String>[];
    SourceUpdateItem item(String id, {bool fail = false}) => SourceUpdateItem(
      id: id,
      name: id,
      detail: 'v1 → v2',
      apply: () async {
        ran.add(id);
        if (fail) throw Exception('boom');
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SourceUpdatesTab(
            flat: true,
            items: [item('a'), item('b', fail: true), item('c')],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Update all'));
    await tester.pumpAndSettle();
    expect(ran, ['a', 'b', 'c']);
  });

  testWidgets('Update all carries on after leaving the tab', (tester) async {
    final first = Completer<void>();
    final ran = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: DefaultTabController(
          length: 3,
          child: Scaffold(
            appBar: AppBar(bottom: sourcesTabBar(const ['One', 'Two', 'Ups'])),
            body: TabBarView(
              children: [
                const Text('page one'),
                const Text('page two'),
                SourceUpdatesTab(
                  flat: true,
                  items: [
                    SourceUpdateItem(
                      id: 'a',
                      name: 'a',
                      detail: '',
                      apply: () {
                        ran.add('a');
                        return first.future;
                      },
                    ),
                    SourceUpdateItem(
                      id: 'b',
                      name: 'b',
                      detail: '',
                      apply: () async => ran.add('b'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Ups'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Update all'));
    await tester.pump();
    await tester.tap(find.text('One'));
    // Not pumpAndSettle: the spinner never settles.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('page one'), findsOneWidget);
    first.complete();
    await tester.pumpAndSettle();
    expect(ran, ['a', 'b']);
    expect(tester.takeException(), isNull);
  });
}
