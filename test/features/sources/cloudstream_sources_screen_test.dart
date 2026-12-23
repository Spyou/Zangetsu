import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:watch_app/core/prefs/source_lang_prefs.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/provider/cloudstream_provider.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/cloudstream_sources_screen.dart';

class _Manager extends CloudStreamManager {
  final groups = [
    for (final tag in ['first', 'second'])
      CsRepoGroup(
        url: 'https://$tag.example/repo.json',
        name: tag,
        owner: '',
        catalog: const [
          CsPluginMeta(
            internalName: 'Bundle',
            name: 'Bundle',
            url: '',
            version: 1,
            language: 'en',
            tvTypes: ['Movies,Anime'],
          ),
          CsPluginMeta(
            internalName: 'Extra',
            name: 'Extra',
            url: '',
            version: 3,
            language: 'hi',
            tvTypes: ['TvSeries', 'NSFW', 'Podcast'],
            status: 0,
          ),
        ],
        sources: [
          CloudStreamProvider(
            name: 'Source $tag',
            lang: 'en',
            types: const ['Movie'],
            sourcePlugin: 'Bundle@1@$tag',
          ),
        ],
      ),
  ];
  String? removedRepo;
  String? removedPlugin;
  bool fail = false;

  @override
  List<CsRepoGroup> get repoGroups => groups;

  @override
  bool isPluginInstalled(
    String internalName, {
    String? repoUrl,
    bool anyProfile = false,
  }) => internalName == 'Bundle';

  @override
  List<CloudStreamProvider> get all => groups.expand((g) => g.sources).toList();

  @override
  Future<void> uninstallPlugin(
    CsPluginMeta plugin, {
    String repoUrl = '',
  }) async {
    if (fail) throw Exception('test failure');
    removedRepo = repoUrl;
    removedPlugin = plugin.internalName;
    groups.removeWhere((g) => g.url == repoUrl);
    notifyListeners();
  }
}

void main() {
  late _Manager manager;
  late ActiveSourceCubit active;

  setUp(() {
    manager = _Manager();
    active = ActiveSourceCubit();
    GetIt.I.registerSingleton<CloudStreamManager>(manager);
    GetIt.I.registerSingleton<AppMode>(const AppMode(isTv: false));
  });

  tearDown(() async {
    await active.close();
    await GetIt.I.reset();
  });

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: const CloudStreamSourcesScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Opens the first repo and picks Uninstall from its source's menu.
  Future<void> openUninstall(WidgetTester tester) async {
    await pump(tester);
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Uninstall'));
    await tester.pumpAndSettle();
  }

  testWidgets('cancel leaves installed sources and active selection alone', (
    tester,
  ) async {
    await openUninstall(tester);
    expect(manager.removedRepo, isNull);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(find.text('Source first'), findsOneWidget);
    expect(active.state, 'allanime');
  });

  testWidgets('uninstall targets only the chosen repository', (tester) async {
    await openUninstall(tester);
    await tester.tap(find.text('Uninstall'));
    await tester.pumpAndSettle();
    expect(manager.removedRepo, 'https://first.example/repo.json');
    expect(manager.removedPlugin, 'Bundle');
    expect(find.text('Source first'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Source second'), findsOneWidget);
  });

  testWidgets('failed uninstall keeps the source and reports the error', (
    tester,
  ) async {
    manager.fail = true;
    await openUninstall(tester);
    await tester.tap(find.text('Uninstall'));
    await tester.pumpAndSettle();
    expect(find.text('Source first'), findsOneWidget);
    expect(find.textContaining('test failure'), findsOneWidget);
  });

  testWidgets('installed controls fit a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(tester);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    expect(find.byType(Switch), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a repo shows only its own list, filtered by category', (
    tester,
  ) async {
    await pump(tester);
    expect(find.byType(FloatingActionButton), findsNothing);
    await tester.tap(find.text('Repositories'));
    await tester.pumpAndSettle();
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.text('1 of 2 installed'), findsNWidgets(2));
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    expect(find.text('Bundle'), findsOneWidget);
    expect(find.text('Extra'), findsOneWidget);
    expect(find.text('Down'), findsOneWidget);
    expect(find.text('18+'), findsOneWidget);
    expect(find.text('18+ 1'), findsOneWidget);
    // A type without its own chip.
    expect(find.text('Others 1'), findsOneWidget);
    expect(find.textContaining('Torrent'), findsNothing);
    // "Movies,Anime" is one string in the repo but two categories here.
    expect(find.text('Movies 1'), findsOneWidget);
    await tester.tap(find.text('Anime 1'));
    await tester.pumpAndSettle();
    expect(find.text('Bundle'), findsOneWidget);
    expect(find.text('Extra'), findsNothing);
  });

  testWidgets('search looks in every repo and names it', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Repositories'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'extra');
    await tester.pumpAndSettle();
    expect(find.textContaining('Hindi • v3 • first'), findsOneWidget);
    expect(find.textContaining('Hindi • v3 • second'), findsOneWidget);
  });

  testWidgets('a repo catalog fits a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(tester);
    await tester.tap(find.text('Repositories'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('first'));
    await tester.pumpAndSettle();
    expect(find.text('Extra'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the language list has every language the repos use', (
    tester,
  ) async {
    GetIt.I.registerSingleton<CloudStreamLangPrefs>(CloudStreamLangPrefs());
    await pump(tester);
    await tester.tap(find.text('Repositories'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Languages'));
    await tester.pumpAndSettle();
    expect(find.text('English  2'), findsOneWidget);
    expect(find.text('Hindi  2'), findsOneWidget);
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
  });
}
