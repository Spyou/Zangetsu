import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/announce/announcement.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/notify/subscription_store.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/features/notify/subscriptions_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

/// A subscribed show whose source isn't on this phone (restored from the account
/// onto a fresh install) says which source to install, so it doesn't just look
/// broken.
class _Catalogue implements CatalogueRepository {
  _Catalogue(this.installed);
  final Set<String> installed;
  @override
  bool hasSource(String sourceId) => installed.contains(sourceId);
  @override
  noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

class _EmptyFeed extends AnnouncementStore {
  @override
  List<Announcement> all() => const [];
  @override
  Future<void> markAllSeen() async {}
}

void main() {
  late Directory dir;
  late SubscriptionStore subs;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('install-hint');
    Hive.init(dir.path);
    await SubscriptionStore.init();
    await sl.reset();
    subs = SubscriptionStore();
    sl.registerSingleton<SubscriptionStore>(subs);
    sl.registerSingleton<AnnouncementStore>(_EmptyFeed());
    sl.registerSingleton<AppMode>(const AppMode(isTv: false));
  });

  tearDown(() async {
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> show(WidgetTester tester, Set<String> installed) async {
    sl.registerSingleton<CatalogueRepository>(_Catalogue(installed));
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SubscriptionsScreen(),
      ),
    );
    await tester.pump();
  }

  Future<void> subscribe(String source, {String? name}) => subs.put(
    Subscription(
      sourceId: source,
      url: 'https://s.test/$source',
      title: 'Show of $source',
      sourceName: name,
    ),
  );

  testWidgets('a missing source is named', (tester) async {
    await tester.runAsync(() => subscribe('cs:Pahe', name: 'AnimePahe'));
    await show(tester, {});
    expect(find.text('Install AnimePahe to get alerts'), findsOneWidget);
  });

  testWidgets('a missing source with no saved name still says to install it', (
    tester,
  ) async {
    await tester.runAsync(() => subscribe('ani:123'));
    await show(tester, {});
    expect(
      find.text('Install this show\'s source to get alerts'),
      findsOneWidget,
    );
  });

  testWidgets('a source that is installed shows no hint', (tester) async {
    await tester.runAsync(() => subscribe('cs:Pahe', name: 'AnimePahe'));
    await show(tester, {'cs:Pahe'});
    expect(find.textContaining('to get alerts'), findsNothing);
    expect(find.text('AnimePahe'), findsOneWidget, reason: 'its name is shown');
  });

  testWidgets('only the show whose source is missing gets the hint', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await subscribe('cs:Here', name: 'Here');
      await subscribe('cs:Gone', name: 'Gone');
    });
    await show(tester, {'cs:Here'});
    expect(find.text('Install Gone to get alerts'), findsOneWidget);
    expect(find.text('Install Here to get alerts'), findsNothing);
  });
}
