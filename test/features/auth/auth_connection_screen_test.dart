import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/features/auth/auth_connection_screen.dart';
import 'package:watch_app/features/onboarding/onboarding_screen_tv.dart';

void main() {
  Future<void> show(
    WidgetTester tester,
    ValueNotifier<AuthConnectionPhase> phase,
  ) => tester.pumpWidget(
    MaterialApp(
      home: AuthConnectionOverlay(
        phase: phase,
        child: const Scaffold(body: Text('Saved library')),
      ),
    ),
  );

  testWidgets('normal launch has no connection screen', (tester) async {
    final phase = ValueNotifier(AuthConnectionPhase.idle);
    await show(tester, phase);
    expect(find.text('Getting things ready…'), findsNothing);
    expect(find.text('Saved library'), findsOneWidget);
  });

  testWidgets('switch shows preparation and confirmation then releases app', (
    tester,
  ) async {
    final phase = ValueNotifier(AuthConnectionPhase.preparing);
    await show(tester, phase);
    expect(find.text('Getting things ready…'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    phase.value = AuthConnectionPhase.ready;
    await tester.pump();
    expect(find.text('All set. Welcome back!'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(phase.value, AuthConnectionPhase.idle);
    expect(find.text('All set. Welcome back!'), findsNothing);
  });

  testWidgets(
    'failed connection never claims success and can reveal saved app',
    (tester) async {
      final phase = ValueNotifier(AuthConnectionPhase.failed);
      await show(tester, phase);
      expect(find.text('All set. Welcome back!'), findsNothing);
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(phase.value, AuthConnectionPhase.idle);
      expect(find.text('Saved library'), findsOneWidget);
    },
  );

  // The way main.dart uses it: above the navigator, with the first page opening
  // while the connection screen is still up.
  Future<ValueNotifier<AuthConnectionPhase>> bootTo(
    WidgetTester tester,
    AuthConnectionPhase shown, {
    required bool isTv,
  }) async {
    GetIt.I.registerSingleton<AppMode>(AppMode(isTv: isTv));
    addTearDown(GetIt.I.reset);
    final phase = ValueNotifier(AuthConnectionPhase.preparing);
    final nav = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: const Scaffold(body: Text('Splash')),
        builder: (_, child) =>
            AuthConnectionOverlay(phase: phase, child: child!),
      ),
    );
    phase.value = shown;
    nav.currentState!.pushReplacement(
      PageRouteBuilder<void>(
        pageBuilder: (_, _, _) => OnboardingScreenTv(onDone: () {}),
        transitionDuration: Duration.zero,
      ),
    );
    await tester.pump();
    await tester.pump();
    return phase;
  }

  String? focused() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return null;
    String? label;
    void visit(Element e) {
      if (e.widget case Text(:final data?)) label ??= data;
      e.visitChildren(visit);
    }

    if (context.widget is! FocusScope) {
      (context as Element).visitChildren(visit);
    }
    return label;
  }

  testWidgets('the remote works on TV once the screen is gone', (tester) async {
    final phase = await bootTo(tester, AuthConnectionPhase.ready, isTv: true);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(phase.value, AuthConnectionPhase.idle);
    expect(focused(), 'Add sources now');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(focused(), "I'll do it later");
  });

  testWidgets('the remote works on TV after Continue', (tester) async {
    final phase = await bootTo(tester, AuthConnectionPhase.failed, isTv: true);
    phase.value = AuthConnectionPhase.idle;
    await tester.pumpAndSettle();
    expect(focused(), 'Add sources now');
  });

  testWidgets('a phone gets no focus of its own', (tester) async {
    await bootTo(tester, AuthConnectionPhase.ready, isTv: false);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(focused(), isNot('Add sources now'));
  });
}
