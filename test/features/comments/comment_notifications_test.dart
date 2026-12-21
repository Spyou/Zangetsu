import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/notify/subscription_store.dart';
import 'package:watch_app/core/supabase/auth_user.dart';
import 'package:watch_app/features/auth/auth_cubit.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/features/comments/comment_notifications.dart';
import 'package:watch_app/features/comments/comments_subject.dart';
import 'package:watch_app/features/notify/subscriptions_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

class _Auth extends Cubit<AuthState> implements AuthCubit {
  _Auth()
    : super(
        const AuthState(
          status: AuthStatus.authenticated,
          user: AuthUser(id: 'u', name: 'ren', email: 'r@x.y'),
        ),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements CommentNotificationsApi {
  _Api(this.items, {this.unread = 0});
  List<CommentNotification> items;
  int unread;
  final calls = <String>[];
  NotifPrefs saved = const NotifPrefs();

  @override
  Future<CommentNotificationsPage> list({int? after}) async {
    calls.add('list');
    return (items: items, next: null, unread: unread);
  }

  @override
  Future<void> markRead([List<int>? ids]) async => calls.add('read');
  @override
  Future<NotifPrefs> prefs() async => saved;
  final muted = <int>[];
  var mutedList = <MutedThread>[];
  @override
  Future<void> muteThread(int commentId, {bool muted = true}) async {
    calls.add('mute:$commentId:$muted');
    muted ? this.muted.add(commentId) : this.muted.remove(commentId);
  }

  @override
  Future<List<MutedThread>> mutedThreads() async => mutedList;
  @override
  Future<void> setPrefs({
    bool? replies,
    bool? votes,
    bool? moderation,
    bool? previews,
  }) async {
    calls.add('prefs:$replies:$votes:$moderation:$previews');
    saved = saved.copyWith(
      replies: replies,
      votes: votes,
      moderation: moderation,
      previews: previews,
    );
  }

  @override
  Future<void> registerToken(String token, String platform) async {}
  @override
  Future<void> unregisterToken(String token) async {}
}

CommentNotification note(
  int id, {
  String who = 'bo',
  String? preview = 'nice take',
  String? subject = 'mal:1:ep:4',
  bool read = false,
  String kind = 'reply',
  String? detail,
}) => CommentNotification.fromJson({
  'id': id,
  'kind': kind,
  'detail': detail,
  'actor_name': who,
  'preview': preview,
  'subject_key': subject,
  'thread_id': 7,
  'comment_id': 9,
  'created_at': '2026-12-20T10:00:00+00:00',
  'read': read,
});

class _Announcements extends AnnouncementStore {
  @override
  List<Announcement> all() => const [];
  @override
  Future<void> markAllSeen() async {}
}

void main() {
  group('commentLink', () {
    test('anime episode, reading chapter, tv episode and movie', () {
      final a = commentLink('mal:21:ep:4')!;
      expect(
        (a.item.url, a.item.type, a.number),
        ('zm://anime/mal:21', ProviderType.anime, 4.0),
      );
      final m = commentLink('mal:9:ch:12.5')!;
      expect(
        (m.item.url, m.item.type, m.number),
        ('zm://manga/mal:9', ProviderType.manga, 12.5),
      );
      final t = commentLink('tmdb:tv:77:s2e3')!;
      expect((t.item.url, t.number), ('zm://tv/tmdb:77', 3.0));
      final f = commentLink('tmdb:movie:5')!;
      expect((f.item.url, f.number), ('zm://movie/tmdb:5', null));
    });
    test('keys with no page give null', () {
      expect(commentLink('mb:3:ch:1'), isNull);
      expect(commentLink(null), isNull);
      expect(commentLink('junk'), isNull);
    });
  });

  group('model', () {
    test('says what happened and where, from the thread key', () {
      expect(note(1).title, 'bo replied to your comment');
      expect(note(1).where, 'Episode 4');
      expect(note(1, subject: 'mal:1:ch:12').where, 'Chapter 12');
      expect(note(1, subject: 'tmdb:tv:5:s1e2').where, 'S1 E2');
      expect(note(1, subject: 'tmdb:movie:5').where, isNull);
      expect(note(1, subject: null).where, isNull);
    });

    test(
      'milestones and moderation notices have their own fixed sentences',
      () {
        expect(
          note(1, kind: 'votes', detail: '25').title,
          'Your comment reached 25 upvotes',
        );
        expect(
          note(1, kind: 'moderation', detail: 'removed').title,
          'A moderator removed your comment',
        );
        expect(
          note(1, kind: 'moderation', detail: 'ai_hidden').title,
          'Your comment is hidden pending review',
        );
        expect(
          note(1, kind: 'moderation', detail: 'reported').title,
          'Your comment is hidden after reports',
        );
        expect(
          note(1, kind: 'moderation', detail: 'banned').title,
          'Commenting is turned off for you',
        );
        expect(
          note(1, kind: 'moderation', detail: 'whatever').title,
          'Update on your comments',
        );
      },
    );

    test('a push-less or odd row still parses', () {
      final n = CommentNotification.fromJson({'id': 3});
      expect((n.actorName, n.preview, n.read), ('Someone', null, false));
    });
  });

  group('Notifications screen', () {
    late Directory dir;
    late _Api api;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('comment-notif');
      Hive.init(dir.path);
      await SubscriptionStore.init();
      await sl.reset();
      api = _Api([
        note(1),
        note(2, who: 'cy', preview: null, read: true),
      ], unread: 1);
      sl.registerSingleton<AnnouncementStore>(_Announcements());
      sl.registerSingleton<SubscriptionStore>(SubscriptionStore());
      sl.registerSingleton<AppMode>(const AppMode(isTv: false));
      sl.registerSingleton<AuthCubit>(_Auth());
      sl.registerSingleton<CommentNotificationsApi>(api);
      commentUnread.value = 1;
    });

    tearDown(() async {
      await sl.reset();
      await Hive.close();
      await dir.delete(recursive: true);
    });

    Future<void> open(WidgetTester tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: SubscriptionsScreen(),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    testWidgets('shows replies with where and the text, and reads them', (
      tester,
    ) async {
      await open(tester);
      expect(find.text('COMMENTS'), findsOneWidget);
      expect(find.text('bo replied to your comment'), findsOneWidget);
      expect(find.text('Episode 4 · nice take'), findsOneWidget);
      expect(find.text('cy replied to your comment'), findsOneWidget);
      expect(api.calls, ['list', 'read']);
      expect(commentUnread.value, 0, reason: 'the bell dot clears');
    });

    testWidgets('milestone and moderation rows show their sentence', (
      tester,
    ) async {
      api.items = [
        note(1, kind: 'votes', detail: '10'),
        note(
          2,
          kind: 'moderation',
          detail: 'banned',
          subject: null,
          preview: null,
        ),
      ];
      await open(tester);
      expect(find.text('Your comment reached 10 upvotes'), findsOneWidget);
      expect(find.text('Commenting is turned off for you'), findsOneWidget);
      expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
      expect(find.byIcon(Icons.shield_outlined), findsOneWidget);
    });

    testWidgets('a reply row can mute its thread, the other kinds cannot', (
      tester,
    ) async {
      api.items = [note(1), note(2, kind: 'votes', detail: '5')];
      await open(tester);
      expect(find.byTooltip('More'), findsOneWidget);
      expect(find.byIcon(Icons.circle), findsNWidgets(2)); // both rows unread
      await tester.tap(find.byTooltip('More'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mute this thread'));
      await tester.pumpAndSettle();
      expect(api.muted, [7]);
      expect(
        find.byIcon(Icons.circle),
        findsOneWidget,
      ); // the muted thread's dot is gone at once
      expect(find.textContaining('Thread muted'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('muted threads are listed and can be unmuted', (tester) async {
      api.mutedList = const [
        MutedThread(threadId: 7, subjectKey: 'mal:1:ep:4', preview: 'big take'),
      ];
      await open(tester);
      await tester.tap(find.byTooltip('Comment notifications'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Muted threads'));
      await tester.pumpAndSettle();
      expect(find.text('big take'), findsOneWidget);
      expect(find.text('Episode 4'), findsWidgets);
      await tester.tap(find.text('Unmute'));
      await tester.pumpAndSettle();
      expect(api.calls, contains('mute:7:false'));
      expect(find.text('No muted threads.'), findsOneWidget);
    });

    testWidgets('the settings sheet has a switch for each kind', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byTooltip('Comment notifications'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Replies to my comments'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Upvote milestones'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Moderator actions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show the comment text'));
      await tester.pumpAndSettle();
      expect(
        api.calls,
        containsAllInOrder([
          'prefs:false:null:null:null',
          'prefs:null:false:null:null',
          'prefs:null:null:false:null',
          'prefs:null:null:null:false',
        ]),
      );
      expect(api.saved.replies, isFalse);
      expect(api.saved.votes, isFalse);
      expect(api.saved.moderation, isFalse);
      expect(api.saved.previews, isFalse);
    });
  });
}
