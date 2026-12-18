import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/profiles/viewer_profile.dart';
import 'package:watch_app/core/supabase/auth_user.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/features/comments/comments_api.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/reader/reader_comments.dart';

import '../comments/comments_cubit_test.dart' show FakeApi, make;

class _Auth extends Cubit<AuthState> implements AuthCubit {
  _Auth(bool signedIn)
    : super(
        signedIn
            ? const AuthState(
                status: AuthStatus.authenticated,
                user: AuthUser(id: 'u', name: 'ren', email: 'r@x.y'),
              )
            : const AuthState(status: AuthStatus.unauthenticated),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<FakeApi> _open(
  WidgetTester tester, {
  int? malId = 5,
  double? chapter = 12,
  bool signedIn = true,
  bool novel = false,
  Size size = const Size(390, 800),
  double textScale = 1,
}) async {
  final api = FakeApi(
    page: CommentsPage(items: [make(1)]),
    me_: const CommentsMe(verified: true, username: 'ren', rulesAccepted: true),
  );
  final account = CommentsAccountCubit(api);
  sl.registerSingleton<CommentsApi>(api);
  sl.registerSingleton<CommentsAccountCubit>(account);
  sl.registerSingleton<AuthCubit>(_Auth(signedIn));
  sl.registerSingleton<ViewerProfileStore>(ViewerProfileStore());
  addTearDown(() async {
    await sl.unregister<CommentsApi>();
    await sl.unregister<CommentsAccountCubit>();
    await sl.unregister<AuthCubit>();
    await sl.unregister<ViewerProfileStore>();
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
        child: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showReaderComments(
                  context,
                  title: 'Some Manga',
                  malId: malId,
                  novel: novel,
                  chapterNumber: chapter,
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('shows the chapter and loads its thread', (tester) async {
    final api = await _open(tester);
    expect(find.text('Comments · Chapter 12'), findsOneWidget);
    expect(find.text('comment 1'), findsOneWidget);
    expect(api.calls.where((c) => c.startsWith('list')), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a half chapter and a novel read the same way', (tester) async {
    await _open(tester, chapter: 12.5, novel: true);
    expect(find.text('Comments · Chapter 12.5'), findsOneWidget);
    expect(find.text('comment 1'), findsOneWidget);
  });

  testWidgets('a chapter with no number has no thread', (tester) async {
    final api = await _open(tester, chapter: null);
    expect(find.text('Comments'), findsOneWidget);
    expect(find.text('No comments for this one.'), findsOneWidget);
    expect(api.calls.where((c) => c.startsWith('list')), isEmpty);
  });

  testWidgets('signed out and no MAL id: says unavailable, asks nobody', (
    tester,
  ) async {
    final api = await _open(tester, malId: null, signedIn: false);
    expect(
      find.text('Comments are not available for this title yet.'),
      findsOneWidget,
    );
    expect(api.calls.where((c) => c.startsWith('list')), isEmpty);
  });

  for (final (w, scale) in [(320.0, 1.0), (360.0, 1.5), (320.0, 2.0)]) {
    testWidgets('fits ${w.toInt()}dp wide at ${scale}x text', (tester) async {
      await _open(tester, size: Size(w, 600), textScale: scale);
      expect(tester.takeException(), isNull);
    });
  }
}
