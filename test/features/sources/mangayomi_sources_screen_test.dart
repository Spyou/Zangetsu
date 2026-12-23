// The screen itself is shared and covered in aniyomi_sources_screen_test.dart.
// This is what Mangayomi adds: a link per type, and tabs for the types.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/mangayomi/mangayomi_manager.dart';
import 'package:watch_app/core/models/source_pref.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/mangayomi_sources_screen.dart';
import 'package:zangetsu_source_bridge/zangetsu_source_bridge.dart';

MangayomiSource source(
  Uri repository,
  int id,
  String name,
  int type, {
  bool nsfw = false,
  String version = '1.0.0',
}) => MangayomiSource(
  repository: repository,
  key: 'mg:${repository.host}:$id',
  id: id,
  name: name,
  baseUrl: Uri.parse('https://$name.example'),
  codeUrl: Uri.parse('https://cdn.example/$name.js'),
  version: version,
  contentType: MangayomiContentType.values[type],
  codeLanguage: MangayomiCodeLanguage.javascript,
  language: 'en',
  isNsfw: nsfw,
);

class FakeMangayomiExtensionService extends MangayomiExtensionService {
  FakeMangayomiExtensionService(this.catalogues) : super(Directory('/unused'));

  final Map<Uri, List<MangayomiSource>> catalogues;
  final List<Uri> _repositories = [];
  final Map<String, InstalledMangayomiSource> _installed = {};
  bool offline = false;

  List<MangayomiSource>? _catalogueFor(Uri url) {
    return catalogues[url];
  }

  @override
  Future<List<Uri>> repositories() async =>
      List.unmodifiable(_repositories.toSet());

  @override
  Future<List<InstalledMangayomiSource>> installed() async =>
      _installed.values.toList();

  @override
  Future<InstalledMangayomiSource> install(MangayomiSource source) async {
    if (offline) throw const HttpException('offline');
    return _installed[source.key] = InstalledMangayomiSource(
      source,
      File('/unused'),
    );
  }

  @override
  Future<void> uninstall(String key) async => _installed.remove(key);

  @override
  Future<void> removeRepository(Uri url) async => _repositories.remove(url);

  @override
  Future<List<MangayomiSource>> addRepository(Uri url) async {
    _repositories.add(url);
    return _catalogueFor(url)!;
  }

  @override
  Future<List<MangayomiSource>> refreshRepository(Uri url) async {
    if (offline) throw const HttpException('offline');
    return _catalogueFor(url)!;
  }
}

/// A source with one switch, and what was saved for it.
class _Manager extends MangayomiManager {
  _Manager(super.service);
  final saved = <(String, String, Object?)>[];

  @override
  Future<List<SourcePref>> sourcePreferences(String sourceId) async => const [
    SourcePref(key: 'hd', type: SourcePrefType.switchToggle, title: 'Use HD'),
  ];

  @override
  Future<bool> setSourcePreference(
    String sourceId,
    String key,
    Object? value,
  ) async {
    saved.add((sourceId, key, value));
    return true;
  }
}

final anime = Uri.parse(
  'https://raw.githubusercontent.com/a/b/x/anime_index.json',
);
final manga = Uri.parse('https://raw.githubusercontent.com/a/b/x/index.json');
final novel = Uri.parse('https://new.example/novel_index.json');

void main() {
  late FakeMangayomiExtensionService service;
  late _Manager manager;
  late ActiveSourceCubit active;

  setUp(() async {
    await sl.reset();
    service = FakeMangayomiExtensionService({
      anime: [
        source(anime, 1, 'Streamer', 1),
        source(anime, 4, 'Adult', 1, nsfw: true),
      ],
      manga: [source(manga, 2, 'Reader', 0)],
      novel: [source(novel, 3, 'Bookish', 2)],
    });
    manager = _Manager(service);
    await manager.init();
    await manager.addRepository(anime);
    await manager.addRepository(manga);
    active = ActiveSourceCubit();
    sl.registerSingleton<MangayomiManager>(manager);
  });

  tearDown(() async {
    await active.close();
    manager.dispose();
    await sl.reset();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      BlocProvider.value(
        value: active,
        child: const MaterialApp(home: MangayomiSourcesScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Finder tab(String text) =>
      find.descendant(of: find.byType(Tab), matching: find.text(text));

  testWidgets('each link is a repo of its own, sorted by the type tabs', (
    tester,
  ) async {
    await pump(tester);
    await tap(tester, tab('Repositories'));
    expect(find.text('a/b'), findsNWidgets(2));
    expect(find.text('Streaming • 0 of 2 installed'), findsOneWidget);
    expect(find.text('Manga • 0 of 1 installed'), findsOneWidget);

    await tap(tester, tab('Manga'));
    expect(find.text('a/b'), findsOneWidget);
    expect(find.text('0 of 1 installed'), findsOneWidget);
    await tap(tester, tab('Novel'));
    expect(find.text('No novel repos added.'), findsOneWidget);

    await tap(tester, tab('Manga'));
    await tap(tester, find.text('a/b'));
    expect(find.text('Reader'), findsOneWidget);
    expect(find.text('Streamer'), findsNothing);
    await tap(tester, find.text('Install'));
    expect(manager.installed.single.source.name, 'Reader');
  });

  testWidgets('installed sources follow the type tabs', (tester) async {
    await manager.install(source(anime, 1, 'Streamer', 1));
    await manager.install(source(manga, 2, 'Reader', 0));
    await pump(tester);
    expect(find.text('Streaming • 1 source'), findsOneWidget);
    expect(find.text('Manga • 1 source'), findsOneWidget);

    // One repo left, so its sources straight away.
    await tap(tester, tab('Manga'));
    expect(find.text('Streamer'), findsNothing);
    await tap(tester, find.text('Reader'));
    expect(active.state, manager.installed.last.source.key);
    await tap(tester, tab('Novel'));
    expect(find.text('No novel sources installed.'), findsOneWidget);
  });

  testWidgets('a setting is saved for its own source', (tester) async {
    await manager.install(source(manga, 2, 'Reader', 0));
    await pump(tester);
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Source settings'));
    await tap(tester, find.text('Use HD'));
    final id = manager.installed.single.source.key;
    expect(manager.saved, [(id, 'hd', true)]);
  });

  testWidgets('a failed update keeps the old version', (tester) async {
    await manager.install(source(manga, 2, 'Reader', 0, version: '0.9.0'));
    await pump(tester);
    await tap(tester, find.text('Updates'));
    await tap(tester, tab('Streaming'));
    expect(find.text('Reader'), findsNothing);
    await tap(tester, tab('Manga'));
    service.offline = true;
    await tap(tester, find.text('Update'));
    expect(manager.installed.single.source.version, '0.9.0');
    service.offline = false;
    await tap(tester, find.text('Update'));
    expect(manager.installed.single.source.version, '1.0.0');
  });

  testWidgets('adding asks the type and explains a wrong link', (tester) async {
    await pump(tester);
    await tap(tester, tab('Repositories'));
    await tap(tester, find.text('Add Mangayomi repo'));
    await tap(tester, find.widgetWithText(ListTile, 'Novel'));
    Future<void> add(String link) async {
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
        link,
      );
      await tester.tap(find.text('Add'));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
    }

    await add('http://new.example/novel_index.json');
    expect(find.text('Use a link that starts with https://'), findsOneWidget);
    await add('$anime');
    expect(
      find.text('The link should end in novel_index.json'),
      findsOneWidget,
    );
    await add('$novel');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(manager.repositories, contains(novel));
    // On the Novel tab, where the new one is.
    expect(find.text('new.example'), findsOneWidget);
    expect(find.text('a/b'), findsNothing);
  });

  testWidgets('removing a link leaves the other one, and what you installed', (
    tester,
  ) async {
    await manager.install(source(manga, 2, 'Reader', 0));
    await pump(tester);
    await tap(tester, tab('Repositories'));
    await tap(tester, tab('Manga'));
    await tap(tester, find.text('a/b'));
    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Remove repo'));
    await tap(tester, find.text('Remove').last);
    expect(manager.repositories, [anime]);
    await tap(tester, tab('Installed'));
    expect(find.text('Reader'), findsOneWidget);
    expect(find.text('Obsolete'), findsOneWidget);
  });

  testWidgets('TV still lists only streaming repos', (tester) async {
    sl.registerSingleton<AppMode>(const AppMode(isTv: true));
    await pump(tester);
    await tester.tap(find.text('Repositories'), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('Mangayomi'), findsWidgets);
    expect(find.text('Reader'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
