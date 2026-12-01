import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/features/onboarding/onboarding_screen.dart';

<<<<<<< HEAD
// Onboarding no longer downloads or installs anything — the app ships with
// zero sources, and this screen's job is just to explain that and point the
// user at Providers. It's now three swiped pages (brand → how sources work →
// the hand-off); "Add sources now" and "I'll do it later" only render on the
// last page, which the tests below jump to directly via the PageView's own
// controller (no drag simulation needed — PageController is public API).
//
// "Add sources now" is never tapped here — it pushes ProvidersHubScreen,
// which pulls in a wide set of DI singletons (CloudStream, Aniyomi, LNReader,
// Mihon managers, ...) not stubbed in this test, mirroring
// onboarding_screen_tv_test.dart's same-scoped coverage for the TV screen.
// "I'll do it later" only touches Hive, so it's exercised directly to cover
// the mark-onboarded behavior.
//
// Also a regression guard from Task E4: Part B's *recommended* AniAura repo
// suggestion lives inside the add-repo dialog only and must never leak into
// this welcome copy.
=======
// First run: a short logo moment, then the account screen (sign in or
// continue without an account), then hand-off to the profile picker. Here no
// AuthCubit is registered, so there is nothing to ask and the screen hands
// off by itself after the intro. The account screen itself needs a real
// AuthCubit (Supabase) and is covered by on-device checks.
>>>>>>> upstream/main

void main() {
  setUp(() {
    GetIt.instance.registerSingleton<AppMode>(const AppMode(isTv: false));
  });

  tearDown(() async {
    await GetIt.instance.reset();
  });

  testWidgets('a failed save of the done flag never traps the user', (
    tester,
  ) async {
    // No Hive box is open here, so saving the flag throws.
    var done = false;
    await tester.pumpWidget(
      MaterialApp(home: OnboardingScreen(onDone: () => done = true)),
    );
    expect(done, isFalse);

    await tester.pump(const Duration(milliseconds: 1600));
    await tester.pump();
    expect(done, isTrue);
  });
}
