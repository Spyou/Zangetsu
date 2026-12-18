import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_gate.dart';
import 'package:watch_app/features/comments/comments_models.dart';

import 'comments_cubit_test.dart';

void main() {
  rulesSheetTests();
  test('usernameProblem mirrors the server rule', () {
    expect(usernameProblem('ren_k.2'), isNull);
    expect(usernameProblem('_ren'), isNotNull);
    expect(usernameProblem('ren_'), isNotNull);
    expect(usernameProblem('re'), isNotNull);
    expect(usernameProblem('a__b'), isNotNull);
    expect(usernameProblem('a..b'), isNotNull);
    expect(usernameProblem('a${'b' * 19}c'), isNotNull); // 21 chars
  });

  Future<(FakeApi, CommentsAccountCubit)> open(
    WidgetTester t, {
    Set<String> taken = const {},
    CommentsMe? me,
  }) async {
    final api = FakeApi(me_: me ?? const CommentsMe(verified: true))
      ..takenNames = {...taken};
    final cubit = CommentsAccountCubit(api);
    await cubit.refresh();
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showUsernameSheet(c, cubit, current: cubit.state.me),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return (api, cubit);
  }

  Finder saveButton() => find.byType(FilledButton);
  bool saveEnabled(WidgetTester t) =>
      t.widget<FilledButton>(saveButton()).onPressed != null;

  testWidgets('a free name shows a tick and enables Save', (t) async {
    await open(t);
    expect(saveEnabled(t), isFalse);
    await t.enterText(find.byType(TextField), 'newname');
    await t.pump(const Duration(milliseconds: 100));
    expect(find.text('Checking…'), findsOneWidget);
    expect(saveEnabled(t), isFalse);
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
    expect(find.text('@newname is free.'), findsOneWidget);
    expect(saveEnabled(t), isTrue);
  });

  testWidgets('a taken name says so, offers free ones and blocks Save', (
    t,
  ) async {
    await open(t, taken: {'ren'});
    await t.enterText(find.byType(TextField), 'ren');
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
    await t.pump();
    expect(find.text('Someone already has @ren.'), findsOneWidget);
    expect(saveEnabled(t), isFalse);
    expect(find.text('Try one of these'), findsOneWidget);
    final chips = find.byType(ActionChip);
    expect(chips, findsWidgets);
    // Tapping one fills the box and it checks out as free.
    await t.tap(chips.first);
    await t.pump(const Duration(milliseconds: 600));
    await t.pump();
    expect(find.textContaining('is free.'), findsOneWidget);
    expect(saveEnabled(t), isTrue);
  });

  testWidgets('a badly shaped name is caught without asking the server', (
    t,
  ) async {
    await open(t);
    await t.enterText(find.byType(TextField), 'a__b');
    await t.pump();
    expect(find.text("Don't put _ or . twice in a row."), findsOneWidget);
    expect(saveEnabled(t), isFalse);
  });

  testWidgets('your own current name is not offered as a change', (t) async {
    await open(
      t,
      me: const CommentsMe(
        verified: true,
        username: 'oldname',
        usernameChangesRemaining: 2,
      ),
    );
    expect(find.text("That's your current username."), findsOneWidget);
    expect(saveEnabled(t), isFalse);
  });
}

void rulesSheetTests() {
  testWidgets('the rules sheet says comments are checked automatically', (
    t,
  ) async {
    final api = FakeApi(me_: const CommentsMe(verified: true, username: 'ren'));
    final cubit = CommentsAccountCubit(api);
    await t.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () => showRulesSheet(c, cubit),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(
      find.text(
        'Comments are checked automatically by a safety service to catch abuse.',
      ),
      findsOneWidget,
    );
    expect(find.text('I agree'), findsOneWidget);
  });
}
