import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/features/comments/admin_panel.dart';
import 'package:watch_app/features/comments/comments_cubit.dart';
import 'package:watch_app/features/comments/comments_models.dart';
import 'package:watch_app/features/comments/moderation.dart';

import 'comments_cubit_test.dart' show FakeApi;
import 'moderation_test.dart' show FakeMod;

StaffMember who(String ref, String role) =>
    StaffMember(ref: ref, username: 'n$ref', role: role);

class FakeAdmin implements AdminApi {
  final staffNow = [who('a', 'admin'), who('m1', 'mod')];
  final paused_ = <String>['mal:5'];
  final calls = <String>[];
  bool refuse = false;

  void _guard() {
    if (refuse) throw const CommentsException('NOT_ALLOWED');
  }

  @override
  Future<List<StaffMember>> staff() async => staffNow;
  @override
  Future<List<StaffMember>> find(String name) async {
    calls.add('find:$name');
    if (name == 'offline') throw const CommentsException('OFFLINE');
    return [who('u1', 'user'), who('m1', 'mod')];
  }

  @override
  Future<void> setRole(String ref, String role) async {
    _guard();
    calls.add('role:$ref:$role');
  }

  @override
  Future<void> setMemberBan(String ref, bool on, {int? days}) async {
    _guard();
    calls.add('ban:$ref:$on:$days');
  }

  @override
  Future<List<String>> paused() async => paused_;
  @override
  Future<void> pause(String subject, bool on) async {
    _guard();
    calls.add('pause:$subject:$on');
  }
}

void main() {
  Future<FakeAdmin> openModeration(WidgetTester tester, String role) async {
    final api = FakeAdmin();
    final account = CommentsAccountCubit(FakeApi(me_: CommentsMe(role: role)));
    await account.refresh();
    sl.registerSingleton<AdminApi>(api);
    sl.registerSingleton<ModerationApi>(FakeMod());
    sl.registerSingleton<CommentsAccountCubit>(account);
    addTearDown(() async {
      await sl.unregister<AdminApi>();
      await sl.unregister<ModerationApi>();
      await sl.unregister<CommentsAccountCubit>();
      await account.close();
    });
    await tester.pumpWidget(const MaterialApp(home: ModerationScreen()));
    await tester.pumpAndSettle();
    return api;
  }

  Future<void> openStaff(WidgetTester tester) async {
    final tab = find.text('Zangetsu Staff');
    await tester.ensureVisible(tab);
    await tester.tap(tab);
    await tester.pumpAndSettle();
  }

  Future<void> searchStaff(WidgetTester tester, String query) async {
    await tester.tap(find.byTooltip('Search members'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), query);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
  }

  testWidgets('staff search opens in the toolbar and clears when closed', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final api = await openModeration(tester, 'admin');
    expect(find.byTooltip('Search members'), findsNothing);
    await openStaff(tester);
    expect(find.text('Staff directory'), findsOneWidget);
    expect(find.text('na'), findsOneWidget);
    expect(find.text('Remove mod'), findsOneWidget);
    expect(find.text('Pause all comments'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);

    await searchStaff(tester, 'ab');
    expect(
      tester.getTopLeft(find.byType(TextField)).dy,
      lessThan(tester.getTopLeft(find.byType(TabBar)).dy),
    );
    expect(api.calls, ['find:ab']);
    expect(find.text('Search results'), findsOneWidget);
    expect(find.text('Make mod'), findsOneWidget);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Staff directory'), findsOneWidget);
    expect(find.text('na'), findsOneWidget);

    await searchStaff(tester, 'ab');
    await tester.tap(find.text('Banned'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('Search members'), findsNothing);
    await openStaff(tester);
    expect(find.text('Staff directory'), findsOneWidget);
  });

  testWidgets('a pending or failed search hides the previous account actions', (
    tester,
  ) async {
    final api = await openModeration(tester, 'admin');
    await openStaff(tester);
    await searchStaff(tester, 'ab');
    expect(find.text('Make mod'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'offline');
    await tester.pump();
    expect(find.text('Make mod'), findsNothing);
    expect(find.text('Ban'), findsNothing);

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(api.calls, ['find:ab', 'find:offline']);
    expect(find.text('Make mod'), findsNothing);
    expect(find.text('Ban'), findsNothing);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.text('Staff directory'), findsOneWidget);
    expect(find.text('Remove mod'), findsOneWidget);
  });

  testWidgets('moderators can search and ban without role controls', (
    tester,
  ) async {
    final api = await openModeration(tester, 'mod');
    await openStaff(tester);
    expect(find.text('Staff directory'), findsOneWidget);
    expect(find.text('na'), findsOneWidget);
    expect(find.text('Remove mod'), findsNothing);
    expect(find.text('Pause all comments'), findsNothing);

    await searchStaff(tester, 'ab');
    expect(find.text('Ban'), findsOneWidget);
    expect(find.text('Make mod'), findsNothing);
    await tester.tap(find.text('Ban'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('7 days'));
    await tester.pumpAndSettle();
    expect(api.calls, ['find:ab', 'ban:u1:true:7']);
    expect(find.text('Unban'), findsOneWidget);
    expect(find.text('nu1 was banned'), findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  test('load brings the staff and what is paused', () async {
    final c = AdminCubit(FakeAdmin());
    await c.load();
    expect(c.state.loading, isFalse);
    expect(c.state.staff.map((s) => s.ref), ['a', 'm1']);
    expect(c.state.paused, ['mal:5']);
    expect(c.state.allPaused, isFalse);
  });

  test('search waits for two letters and shows the results', () async {
    final api = FakeAdmin();
    final c = AdminCubit(api);
    await c.search('a');
    expect(c.state.results, isNull);
    expect(api.calls, isEmpty);
    await c.search('  ab ');
    expect(api.calls, ['find:ab']);
    expect(c.state.results!.length, 2);
    await c.search('');
    expect(c.state.results, isNull);
  });

  test('making a mod updates the staff list and the search result', () async {
    final api = FakeAdmin();
    final c = AdminCubit(api);
    await c.load();
    await c.search('ab');
    await c.setMod(who('u1', 'user'), true);
    expect(api.calls.last, 'role:u1:mod');
    expect(c.state.staff.map((s) => s.ref), ['a', 'u1', 'm1']);
    expect(c.state.results!.firstWhere((r) => r.ref == 'u1').isMod, isTrue);
  });

  test('removing a mod drops them from the staff list', () async {
    final api = FakeAdmin();
    final c = AdminCubit(api);
    await c.load();
    await c.setMod(who('m1', 'mod'), false);
    expect(api.calls.last, 'role:m1:user');
    expect(c.state.staff.map((s) => s.ref), ['a']);
  });

  test('pause all, and resume one thing', () async {
    final api = FakeAdmin();
    final c = AdminCubit(api);
    await c.load();
    await c.setPaused('*', true);
    expect(c.state.allPaused, isTrue);
    await c.setPaused('mal:5', false);
    expect(c.state.paused, ['*']);
    expect(api.calls, ['pause:*:true', 'pause:mal:5:false']);
  });

  test('a refusal is thrown and nothing changes', () async {
    final api = FakeAdmin()..refuse = true;
    final c = AdminCubit(api);
    await c.load();
    await expectLater(
      c.setMod(who('u1', 'user'), true),
      throwsA(isA<CommentsException>()),
    );
    await expectLater(
      c.setPaused('*', true),
      throwsA(isA<CommentsException>()),
    );
    expect(c.state.staff.length, 2);
    expect(c.state.allPaused, isFalse);
  });
}
