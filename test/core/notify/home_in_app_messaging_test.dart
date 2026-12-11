import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/notify/home_in_app_messaging.dart';

void main() {
  testWidgets('enables messaging only when Home is selected and uncovered', (
    tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final selected = ValueNotifier(false);
    final visibility = <bool>[];
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);

    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: nav,
        home: ValueListenableBuilder<bool>(
          valueListenable: selected,
          builder: (context, active, _) => HomeInAppMessaging(
            selected: active,
            setHomeVisible: (value) async => visibility.add(value),
            child: const SizedBox.shrink(),
          ),
        ),
      ),
    );
    expect(visibility, isEmpty);

    selected.value = true;
    await tester.pumpAndSettle();
    expect(visibility, [true]);

    // A native dialog takes window focus while Home remains visible.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(visibility, [true]);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(visibility, [true]);

    nav.currentState!.push<void>(
      DialogRoute<void>(
        context: nav.currentContext!,
        builder: (_) => const AlertDialog(title: Text("Who's watching?")),
      ),
    );
    await tester.pumpAndSettle();
    expect(visibility, [true, false]);

    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(visibility, [true, false, true]);

    selected.value = false;
    await tester.pumpAndSettle();
    expect(visibility, [true, false, true, false]);
  });
}
