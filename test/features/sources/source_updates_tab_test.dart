import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/sources/sources_ui.dart';

void main() {
  Widget host(List<SourceUpdateItem> items) => MaterialApp(
    home: Scaffold(body: SourceUpdatesTab(items: items)),
  );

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
}
