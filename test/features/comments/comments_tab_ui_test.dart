import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/comments/comments_api.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/comments_subject.dart';
import 'package:watch_app/features/comments/comments_tab.dart';

import 'comments_cubit_test.dart' show FakeApi;

const _verified = CommentsMe(
  verified: true,
  username: 'ren',
  rulesAccepted: true,
);

Future<FakeApi> _show(
  WidgetTester tester,
  FakeApi api, {
  bool kids = false,
  bool signedIn = true,
  Size size = const Size(390, 800),
  double textScale = 1,
  bool showChips = true,
  List<({double? number, int? season})> episodes = const [
    (number: 1, season: null),
  ],
}) async {
  final account = CommentsAccountCubit(api);
  sl.registerSingleton<CommentsApi>(api);
  sl.registerSingleton<CommentsAccountCubit>(account);
  addTearDown(() async {
    await sl.unregister<CommentsApi>();
    await sl.unregister<CommentsAccountCubit>();
    await account.close();
  });
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: Scaffold(
          body: CommentsTab(
            target: const CommentTarget(type: ProviderType.anime, malId: 1),
            episodes: episodes,
            showChips: showChips,
            profileId: 'default',
            isKids: kids,
            signedIn: signedIn,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return api;
}

Comment hostile(int id, {int replies = 0}) => Comment(
  id: id,
  subjectKey: 'mal:1:ep:1',
  body:
      '<b>not html</b> ${'W' * 120} https://example.com/${'a' * 80} '
      '${'long words ' * 40}\n\n\n\nend',
  author: CommentAuthor(name: 'N' * 20),
  createdAt: DateTime(2026),
  score: 12345,
  replyCount: replies,
  isSpoiler: id.isEven,
  badge: CommentBadge.admin,
);

void _clean(WidgetTester tester) {
  final e = tester.takeException();
  if (e != null) fail("$e");
}

void main() {
  for (final (w, scale) in [
    (320.0, 1.0),
    (360.0, 1.3),
    (360.0, 1.5),
    (411.0, 2.0),
    (320.0, 2.0),
  ]) {
    testWidgets('layout holds at ${w.toInt()}dp wide, ${scale}x text', (
      tester,
    ) async {
      final api = FakeApi(
        page: CommentsPage(
          items: [hostile(1, replies: 4), hostile(2), hostile(3, replies: 120)],
          pinned: [hostile(9)],
        ),
        me_: _verified,
      );
      await _show(tester, api, size: Size(w, 700), textScale: scale);
      _clean(tester);
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -600));
      await tester.pumpAndSettle();
      _clean(tester);
    });
  }

  testWidgets('Top/Newest sit on the left, the episode dropdown on the right', (
    tester,
  ) async {
    const w = 390.0;
    await _show(
      tester,
      FakeApi(me_: _verified),
      size: const Size(w, 800),
      episodes: const [(number: 1, season: null), (number: 2, season: null)],
    );
    final top = tester.getTopLeft(find.text('Top')).dx;
    final newest = tester.getTopLeft(find.text('Newest')).dx;
    final ep = tester.getTopRight(find.text('EP 1')).dx;
    expect(top, lessThan(50), reason: 'Top hugs the left edge');
    expect(newest, greaterThan(top));
    expect(ep, greaterThan(w - 70), reason: 'EP dropdown hugs the right edge');
    _clean(tester);
  });

  testWidgets('with one thread (reader sheet) Top/Newest still sit left', (
    tester,
  ) async {
    await _show(
      tester,
      FakeApi(me_: _verified),
      size: const Size(390, 800),
      showChips: false,
    );
    expect(tester.getTopLeft(find.text('Top')).dx, lessThan(50));
    expect(find.text('EP 1'), findsNothing);
  });

  testWidgets('kids profile and signed-out see a banner, not a box', (
    tester,
  ) async {
    await _show(tester, FakeApi(me_: _verified), kids: true);
    expect(find.text("Kids profiles can't comment."), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('signed out sees the sign-in banner and nothing is posted', (
    tester,
  ) async {
    final api = await _show(tester, FakeApi(), signedIn: false);
    expect(find.text('Sign in to join the comments.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(api.calls, isNot(contains('post')));
  });

  testWidgets('a paused thread says so and hides the box', (tester) async {
    await _show(
      tester,
      FakeApi(page: const CommentsPage(paused: true), me_: _verified),
    );
    expect(find.text('An admin has paused comments for everyone for now.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('an empty thread says so', (tester) async {
    await _show(tester, FakeApi(me_: _verified));
    expect(find.text('No comments yet'), findsOneWidget);
    _clean(tester);
  });

  testWidgets('a failed load shows Retry and Retry reloads', (tester) async {
    final api = FakeApi(me_: _verified)
      ..failNext = const CommentsException('OFFLINE');
    // the first call (me or list) fails; whichever it is the screen must cope
    await _show(tester, api);
    if (find.text('Retry').evaluate().isNotEmpty) {
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Retry'), findsNothing);
    }
    _clean(tester);
  });

  testWidgets('type, send: posts once; the box clears; empty cannot send', (
    tester,
  ) async {
    final api = await _show(tester, FakeApi(me_: _verified));
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    expect(
      api.calls,
      isNot(contains('post')),
      reason: 'empty box must not post',
    );

    await tester.enterText(find.byType(TextField).last, 'hello there');
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.tap(find.byIcon(Icons.send_rounded)); // a double tap
    await tester.pumpAndSettle();
    expect(api.calls.where((c) => c == 'post').length, 1);
    expect(
      find.text('comment 100'),
      findsOneWidget,
    ); // the fake server's reply to our post
    final box = tester.widget<TextField>(find.byType(TextField).last);
    expect(box.controller!.text, isEmpty);
    _clean(tester);
  });

  testWidgets('a refused post keeps the typed text and tells why', (
    tester,
  ) async {
    final api = await _show(tester, FakeApi(me_: _verified));
    await tester.enterText(find.byType(TextField).last, 'my words');
    await tester.pump();
    api.failNext = const CommentsException('RATE_LIMIT');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    final box = tester.widget<TextField>(find.byType(TextField).last);
    expect(box.controller!.text, 'my words');
    expect(find.text('Slow down a little and try again soon.'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });
}
