import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/settings/settings_route.dart';

void main() {
  testWidgets('settings page fades in and out, finishing on time', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: key,
        home: const Scaffold(body: Text('home')),
      ),
    );
    key.currentState!.push(
      SettingsContainerExpandRoute<void>(
        builder: (_) => const Scaffold(body: Text('page')),
      ),
    );

    final fade = find.ancestor(
      of: find.text('page'),
      matching: find.byType(FadeTransition),
    );
    double opacity() => tester.widget<FadeTransition>(fade.first).opacity.value;

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
    expect(opacity(), lessThan(1.0));
    await tester.pump(const Duration(milliseconds: 300));
    expect(opacity(), 1.0);

    key.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('page'), findsNothing);
    expect(find.text('home'), findsOneWidget);
  });
}
