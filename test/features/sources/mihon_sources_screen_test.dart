// The screen itself is shared with Aniyomi and covered in
// aniyomi_sources_screen_test.dart. This is what Mihon adds: a source per
// language, its own manager, prefs and boxes, and repos with 1700 extensions.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/aniyomi/aniyomi_repo.dart';
import 'package:watch_app/core/mihon/mihon_extension_service.dart';
import 'package:watch_app/core/mihon/mihon_manager.dart';
import 'package:watch_app/core/mihon/mihon_provider.dart';
import 'package:watch_app/core/prefs/source_lang_prefs.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/mihon_repo_tab.dart';
import 'package:watch_app/features/sources/mihon_sources_screen.dart';

const _repo = 'https://raw.githubusercontent.com/alice/manga/repo';

class _Langs extends MangaLangPrefs {
  Set<String>? langs = {'en', 'es'};
  @override
  Set<String>? get enabled => langs;
  @override
  Future<void> setEnabled(Set<String> value) async {
    langs = value;
    notifyListeners();
  }
}

MihonProvider _source(int id, String name, String lang, {String? pkg}) =>
    MihonProvider(
      info: MihonSourceInfo(
        id: id,
        name: name,
        lang: lang,
        baseUrl: '',
        pkg: pkg ?? 'pkg.${name.toLowerCase()}',
        nsfw: false,
        version: '1.4.1',
        versionCode: 1,
      ),
    );

AniyomiRepoEntry _entry(String name, {String lang = 'en', int code = 1}) =>
    AniyomiRepoEntry(
      name: name,
      pkg: 'pkg.${name.toLowerCase()}',
      apk: '$name.apk',
      lang: lang,
      version: '1.4.$code',
      code: code,
      nsfw: false,
      sources: const [],
      repoBaseUrl: _repo,
    );

void main() {
  late MihonManager manager;
  late ActiveSourceCubit active;
  late _Langs langs;
  var entries = <AniyomiRepoEntry>[];

  // In memory: real file writes never finish under the test clock.
  setUpAll(() async {
    await Hive.openBox<String>(kMihonReposBoxName, bytes: Uint8List(0));
    await Hive.openBox<dynamic>(
      MihonExtensionService.installedBoxName,
      bytes: Uint8List(0),
    );
  });
  tearDownAll(Hive.close);

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(
        const MethodChannel('zangetsu/mihon'),
        (_) async => false,
      )
      ..setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => '/nowhere',
      );
    await Hive.box<dynamic>(MihonExtensionService.installedBoxName).clear();
    entries = [_entry('MangaDex', lang: 'all'), _entry('Solo')];
    manager = MihonManager();
    active = ActiveSourceCubit();
    langs = _Langs();
    GetIt.I
      ..registerSingleton<MihonManager>(manager)
      ..registerSingleton<MangaLangPrefs>(langs);
  });
  tearDown(() async {
    await active.close();
    await GetIt.I.reset();
  });

  Future<void> pump(WidgetTester tester, {bool repo = true}) async {
    final box = Hive.box<String>(kMihonReposBoxName);
    await box.clear();
    if (repo) await box.add(_repo);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: MihonSourcesScreen(fetchIndex: (_) async => entries),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('says so when there is nothing yet, and adds a repo', (
    tester,
  ) async {
    await pump(tester, repo: false);
    expect(find.text('No Mihon sources installed.'), findsOneWidget);
    await tap(tester, find.text('Repositories'));
    expect(find.textContaining('No Mihon repos added yet'), findsOneWidget);
    await tap(tester, find.text('Add Mihon repo'));
    expect(find.byType(MihonAddRepoDialog), findsOneWidget);
  });

  testWidgets('the languages of an extension share a row that opens', (
    tester,
  ) async {
    manager.registerAll([
      _source(1, 'MangaDex', 'en'),
      _source(2, 'MangaDex', 'es-419'),
      _source(3, 'MangaDex', 'fr'), // not one of the chosen languages
      _source(4, 'Solo', 'en'),
    ]);
    await pump(tester);
    expect(find.text('MangaDex'), findsOneWidget);
    expect(find.textContaining('2 languages • v1.4.1'), findsOneWidget);
    expect(find.text('Solo'), findsOneWidget);
    expect(find.text('Spanish'), findsNothing);

    await tap(tester, find.text('MangaDex'));
    expect(find.text('es-419'), findsOneWidget);
    await tap(tester, find.text('Spanish'));
    expect(active.state, 'mihon:2');

    // Uninstalling takes the hidden languages too, so say how many.
    await tap(tester, find.byTooltip('More').first);
    expect(find.text('Uninstall (removes 3 sources)'), findsOneWidget);
  });

  testWidgets('different sites in one extension keep their own rows', (
    tester,
  ) async {
    manager.registerAll([
      _source(1, 'Site A', 'en', pkg: 'pkg.multi'),
      _source(2, 'Site B', 'en', pkg: 'pkg.multi'),
    ]);
    await pump(tester);
    expect(find.text('Site A'), findsOneWidget);
    expect(find.text('Site B'), findsOneWidget);
  });

  testWidgets('no chosen language still leaves the extension listed', (
    tester,
  ) async {
    langs.langs = {'ja'};
    manager.register(_source(1, 'Solo', 'en'));
    await pump(tester);
    expect(find.text('Solo'), findsOneWidget);
  });

  testWidgets('one update for all languages of an extension', (tester) async {
    entries = [_entry('MangaDex', lang: 'all', code: 2)];
    manager.registerAll([
      _source(1, 'MangaDex', 'en'),
      _source(2, 'MangaDex', 'es'),
    ]);
    await pump(tester);
    expect(find.text('Update'), findsOneWidget);
    await tap(tester, find.text('Updates'));
    expect(find.textContaining('v1.4.1 → v1.4.2'), findsOneWidget);
  });

  testWidgets('uninstall removes the extension', (tester) async {
    manager.register(_source(1, 'Solo', 'en'));
    await pump(tester);
    await tap(tester, find.byTooltip('More').first);
    await tap(tester, find.text('Uninstall'));
    await tap(tester, find.text('Uninstall').last);
    // Looking for the APK file is real I/O.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
    expect(manager.all, isEmpty);
  });

  testWidgets('a huge repo only builds the rows on screen', (tester) async {
    entries = [for (var i = 0; i < 1700; i++) _entry('Source $i')];
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    expect(find.text('0 of 1700 installed'), findsOneWidget);
    await tap(tester, find.text('alice/manga'));
    expect(
      find.text('Install', skipOffstage: false).evaluate().length,
      lessThan(40),
    );
  });
}
