import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/features/stats/stats_screen.dart';

void main() {
  testWidgets('a profile with nothing finished still draws both tabs', (
    tester,
  ) async {
    await GetIt.instance.reset();
    await tester.pumpWidget(const MaterialApp(home: StatsScreen()));
    await tester.pump();
    expect(find.text('Watching'), findsOneWidget);
    expect(find.textContaining('0'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Reading'));
    await tester.pump();
    expect(find.text('chapters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
