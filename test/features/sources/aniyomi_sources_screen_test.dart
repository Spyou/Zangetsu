import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_extension_service.dart';
import 'package:watch_app/core/aniyomi/aniyomi_provider.dart';
import 'package:watch_app/core/aniyomi/aniyomi_repo.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/hive/source_origin_store.dart';
import 'package:watch_app/core/prefs/source_lang_prefs.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/aniyomi_repo_tab.dart';
import 'package:watch_app/features/sources/aniyomi_sources_screen.dart';

const _one = 'https://raw.githubusercontent.com/alice/anime/repo';
const _two = 'https://raw.githubusercontent.com/bob/anime/repo';

class _Langs extends AnimeLangPrefs {
  Set<String>? langs = {'en'};
  @override
  Set<String>? get enabled => langs;
  @override
  Future<void> setEnabled(Set<String> value) async {
    langs = value;
    notifyListeners();
  }
}

AniyomiRepoEntry _entry(
  String repo,
  String name, {
  String lang = 'en',
  int code = 1,
  bool nsfw = false,
  List<String> langs = const [],
}) => AniyomiRepoEntry(
  name: name,
  pkg: 'pkg.${name.toLowerCase()}',
  apk: '$name.apk',
  lang: lang,
  version: '14.$code',
  code: code,
  nsfw: nsfw,
  sources: [
    for (final l in langs)
      AniyomiRepoSource(id: l.hashCode, name: name, lang: l, baseUrl: ''),
  ],
  repoBaseUrl: repo,
);

AniyomiProvider _source(
  int id,
  String name,
  String pkg, {
  String lang = 'en',
}) => AniyomiProvider(
  info: AniyomiSourceInfo(
    id: id,
    name: name,
    lang: lang,
    baseUrl: '',
    pkg: 'pkg.$pkg',
    nsfw: false,
    version: '14.1',
    versionCode: 1,
  ),
);

void main() {
  late AniyomiManager manager;
  late ActiveSourceCubit active;
  late _Langs langs;
  late Map<String, List<AniyomiRepoEntry>> repos;

  // In memory: real file writes never finish under the test clock.
  setUpAll(() async {
    await Hive.openBox<String>(kAniyomiReposBoxName, bytes: Uint8List(0));
    await Hive.openBox<dynamic>(
      AniyomiExtensionService.installedBoxName,
      bytes: Uint8List(0),
    );
  });
  tearDownAll(Hive.close);

  void install(List<AniyomiProvider> sources) {
    manager.registerAll(sources);
    for (final s in sources) {
      Hive.box<dynamic>(
        AniyomiExtensionService.installedBoxName,
      ).put(s.info.pkg, '/nowhere/none.apk');
    }
  }

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('zangetsu/aniyomi'),
          (_) async => false,
        );
    await Hive.box<dynamic>(AniyomiExtensionService.installedBoxName).clear();
    repos = {
      _one: [
        _entry(_one, 'Alpha', nsfw: true),
        _entry(_one, 'Espanol', lang: 'es'),
        _entry(_one, 'Everything', lang: 'all'),
        _entry(_one, 'Pair', lang: 'all', langs: ['es', 'fr']),
      ],
      _two: [_entry(_two, 'Beta')],
    };
    manager = AniyomiManager();
    active = ActiveSourceCubit();
    langs = _Langs();
    GetIt.I
      ..registerSingleton<AniyomiManager>(manager)
      ..registerSingleton<AnimeLangPrefs>(langs)
      ..registerSingleton<AppMode>(const AppMode(isTv: false));
  });
  tearDown(() async {
    await active.close();
    await GetIt.I.reset();
  });

  Future<void> pump(WidgetTester tester, {List<String>? urls}) async {
    final box = Hive.box<String>(kAniyomiReposBoxName);
    await box.clear();
    await box.addAll(urls ?? [_one, _two]);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: AniyomiSourcesScreen(
            fetchIndex: (url) async => repos[url] ?? (throw Exception('down')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('installed sources are grouped by repo, strays under Other', (
    tester,
  ) async {
    install([
      _source(1, 'Alpha', 'alpha'),
      _source(2, 'Beta', 'beta'),
      // Hidden by the language filter in the repo lists, but it is installed.
      _source(3, 'Gone', 'gone', lang: 'es'),
    ]);
    await pump(tester);
    expect(find.text('alice/anime'), findsOneWidget);
    expect(find.text('bob/anime'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);

    await tap(tester, find.text('Other'));
    expect(find.textContaining('Gone'), findsOneWidget);
    expect(find.textContaining('Obsolete'), findsOneWidget);
    expect(find.textContaining('Spanish • v14.1'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);
  });

  testWidgets('a repo that is down does not make its sources obsolete', (
    tester,
  ) async {
    repos.remove(_two);
    install([_source(1, 'Alpha', 'alpha'), _source(2, 'Beta', 'beta')]);
    await pump(tester);
    await tap(tester, find.text('Other'));
    expect(find.textContaining('Beta'), findsOneWidget);
    expect(find.textContaining('Obsolete'), findsNothing);
  });

  testWidgets('one repo shows its sources at once; tapping one activates it', (
    tester,
  ) async {
    install([_source(1, 'Alpha', 'alpha')]);
    await pump(tester, urls: [_one]);
    await tap(tester, find.text('Alpha'));
    expect(active.state, 'ani:1');
  });

  testWidgets('the repo lists follow the language choice', (tester) async {
    await pump(tester);
    expect(find.byType(FloatingActionButton), findsNothing);
    await tap(tester, find.text('Repositories'));
    expect(find.byType(FloatingActionButton), findsOneWidget);
    expect(find.text('0 of 4 installed'), findsOneWidget);

    await tap(tester, find.text('alice/anime'));
    expect(find.textContaining('Alpha'), findsOneWidget);
    expect(find.textContaining('18+'), findsOneWidget);
    expect(find.text('Everything'), findsOneWidget);
    expect(find.text('Espanol'), findsNothing);
    expect(find.text('Pair'), findsNothing);

    // Any one of its languages is enough for a multi-language extension.
    langs.setEnabled({'fr'});
    await tester.pumpAndSettle();
    expect(find.text('Pair'), findsOneWidget);
    expect(find.textContaining('Alpha'), findsNothing);

    await tap(tester, find.byTooltip('Languages'));
    expect(find.textContaining('Spanish'), findsOneWidget);
    await tap(tester, find.text('Show all'));
    expect(langs.langs, containsAll(['en', 'es', 'fr']));
  });

  testWidgets('search looks in every repo and names it', (tester) async {
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    await tester.enterText(find.byType(TextField), 'beta');
    await tester.pumpAndSettle();
    expect(find.textContaining('bob/anime'), findsOneWidget);
    expect(find.byType(FloatingActionButton), findsNothing);
  });

  testWidgets('a repo that fails to load can be retried', (tester) async {
    final list = repos.remove(_two)!;
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    expect(find.text('Failed to load'), findsOneWidget);
    await tap(tester, find.text('bob/anime'));
    repos[_two] = list;
    await tap(tester, find.text('Retry'));
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('updates are only offered for what is still installed', (
    tester,
  ) async {
    install([_source(1, 'Alpha', 'alpha')]);
    repos[_one] = [
      _entry(_one, 'Alpha', code: 2),
      _entry(_one, 'Removed', code: 2),
    ];
    await pump(tester);
    await tap(tester, find.text('Updates'));
    expect(find.textContaining('v14.1 → v14.2'), findsOneWidget);
    expect(find.text('Removed'), findsNothing);
  });

  testWidgets('nothing is called up to date while a repo is down', (
    tester,
  ) async {
    final list = repos.remove(_two)!;
    install([_source(1, 'Alpha', 'alpha')]);
    await pump(tester);
    await tap(tester, find.text('Updates'));
    expect(find.text('Everything is up to date'), findsNothing);
    repos[_two] = list;
    await tap(tester, find.text('Retry'));
    expect(find.text('Everything is up to date'), findsOneWidget);
  });

  testWidgets('uninstall says and removes every source of the extension', (
    tester,
  ) async {
    install([_source(1, 'Movie', 'both'), _source(2, 'Tv', 'both')]);
    await pump(tester, urls: []);
    await tap(tester, find.byTooltip('More').first);
    await tap(tester, find.text('Uninstall (removes 2 sources)'));
    expect(manager.all, hasLength(2));
    await tap(tester, find.text('Uninstall').last);
    // Deleting the APK file is real I/O.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    expect(manager.all, isEmpty);
    expect(
      Hive.box<dynamic>(
        AniyomiExtensionService.installedBoxName,
      ).containsKey('pkg.both'),
      isFalse,
    );
  });

  testWidgets('fits a narrow phone with long names', (tester) async {
    tester.view
      ..physicalSize = const Size(320, 640)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const long = 'A very long extension name that goes on and on';
    repos[_one] = [_entry(_one, long, nsfw: true)];
    install([_source(1, long, 'x')]);
    await pump(tester, urls: [_one]);
    expect(tester.takeException(), isNull);
    await tap(tester, find.text('Repositories'));
    await tap(tester, find.text('alice/anime'));
    expect(tester.takeException(), isNull);
  });

  test('the origin store is quiet without its box', () {
    SourceOriginStore.record('a', 'b');
    expect(SourceOriginStore.repoFor('a'), isNull);
  });
}
