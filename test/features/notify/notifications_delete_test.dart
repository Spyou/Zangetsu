import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/notify/subscription_store.dart';
import 'package:watch_app/features/notify/subscriptions_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

/// Every notification can be deleted, and Undo brings it back.
///
/// The store is an in-memory stand-in: the real one writes Hive files, which a
/// widget test's fake clock never advances. The store's own behaviour (deletes
/// stick, undo, clear all) is covered in `announcement_delete_test.dart`; this
/// checks the SCREEN calls it and hides rows the way Dismissible requires.
class _MemStore extends AnnouncementStore {
  final Map<String, Map> items = {};
  final Set<String> deleted = {};

  @override
  List<Announcement> all() => [
    for (final r in items.values) Announcement.fromMap(r),
  ];

  @override
  Future<void> markAllSeen() async {}

  @override
  bool isDeleted(String id) => deleted.contains(id);

  @override
  Future<Map?> remove(String id) async {
    final raw = items.remove(id);
    deleted.add(id);
    return raw;
  }

  @override
  Future<List<Map>> clearAll() async {
    final removed = items.values.toList();
    deleted.addAll(items.keys);
    items.clear();
    return removed;
  }

  @override
  Future<void> putBack(Map raw) async {
    final id = raw['id'].toString();
    deleted.remove(id);
    items[id] = raw;
  }
}

Map _row(String id, String title) => {
  'id': id,
  'title': title,
  'body': 'body $id',
  'type': 'info',
};

void main() {
  late Directory dir;
  late _MemStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('notify-ui');
    Hive.init(dir.path);
    await SubscriptionStore.init();
    await sl.reset();
    store = _MemStore();
    store.items['one'] = _row('one', 'First news');
    store.items['two'] = _row('two', 'Second news');
    sl.registerSingleton<AnnouncementStore>(store);
    sl.registerSingleton<SubscriptionStore>(SubscriptionStore());
    sl.registerSingleton<AppMode>(const AppMode(isTv: false));
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SubscriptionsScreen(),
      ),
    );
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    // A swipe is two animations in a row (slide, then collapse), and the delete
    // fires when the second one ends; each pump advances one frame.
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 400));
    }
  }

  testWidgets('the close button deletes one item; Undo brings it back', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('First news'), findsOneWidget);
    expect(find.text('Second news'), findsOneWidget);

    await tester.tap(find.byTooltip('Delete').first);
    await settle(tester);
    expect(store.deleted, hasLength(1));
    expect(find.text('Notification deleted'), findsOneWidget);
    expect(find.byTooltip('Delete'), findsOneWidget, reason: 'one row left');

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(store.deleted, isEmpty);
    expect(find.byTooltip('Delete'), findsNWidgets(2));
  });

  testWidgets('swiping a notification deletes it without a framework error', (
    tester,
  ) async {
    await pump(tester);
    await tester.drag(find.text('First news'), const Offset(-700, 0));
    await settle(tester);
    expect(find.text('First news'), findsNothing);
    expect(store.deleted, contains('one'));
    // A Dismissible that is still in the tree after it was dismissed throws
    // during the frame; the test fails on any such error.
    expect(tester.takeException(), isNull);
  });

  testWidgets('Clear all asks first, then removes everything, with Undo', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Clear all'));
    await settle(tester);
    expect(find.text('Clear all notifications?'), findsOneWidget);
    expect(store.items, hasLength(2), reason: 'nothing before confirming');

    await tester.tap(find.text('Clear all').last);
    await settle(tester);
    expect(store.items, isEmpty);
    expect(find.text('Notifications cleared'), findsOneWidget);

    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(store.items, hasLength(2));
    expect(find.text('First news'), findsOneWidget);
  });

  testWidgets('cancelling Clear all deletes nothing', (tester) async {
    await pump(tester);
    await tester.tap(find.byTooltip('Clear all'));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);
    expect(store.items, hasLength(2));
    expect(find.text('First news'), findsOneWidget);
  });
}
