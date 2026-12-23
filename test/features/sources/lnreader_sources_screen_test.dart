// The screen itself is shared and covered in aniyomi_sources_screen_test.dart.
// This is what novels add: plugins instead of APKs, languages under their own
// names, and versions that are text.
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart' show sl;
import 'package:watch_app/core/lnreader/lnreader_extension_service.dart';
import 'package:watch_app/core/lnreader/lnreader_manager.dart';
import 'package:watch_app/core/lnreader/novel_lang_prefs.dart';
import 'package:watch_app/core/state/active_source_cubit.dart';
import 'package:watch_app/features/sources/lnreader_sources_screen.dart';

const _repo =
    'https://raw.githubusercontent.com/alice/novels/main/plugins.min.json';

LnReaderPluginMeta _meta(
  String name, {
  String lang = 'English',
  String version = '1.0.9',
}) => LnReaderPluginMeta(
  id: name.toLowerCase(),
  name: name,
  site: 'https://${name.toLowerCase()}.test/',
  lang: lang,
  version: version,
  url: 'https://cdn.test/$name.js',
  iconUrl: '',
);

class _Service extends LnReaderExtensionService {
  _Service() : super(httpGet: (_) async => '');
  final stored = <String, LnReaderPluginMeta>{};
  List<LnReaderPluginMeta>? catalog = [];

  @override
  Future<List<LnReaderPluginMeta>> fetchIndex(String indexUrl) async =>
      catalog ?? (throw StateError('unreachable'));
  @override
  Future<void> install(LnReaderPluginMeta meta) async => stored[meta.id] = meta;
  @override
  List<LnReaderPluginMeta> installed() => stored.values.toList();
  @override
  Future<void> uninstall(String id) async => stored.remove(id);
}

class _Langs extends NovelLangPrefs {
  Set<String>? langs;
  @override
  Set<String>? get enabled => langs;
  @override
  Future<void> setEnabled(Set<String> value) async {
    langs = value;
    notifyListeners();
  }
}

void main() {
  late _Service service;
  late LnReaderManager manager;
  late ActiveSourceCubit active;
  late _Langs langs;

  // In memory: real file writes never finish under the test clock.
  setUpAll(
    () => Hive.openBox<String>(kLnReaderReposBoxName, bytes: Uint8List(0)),
  );
  tearDownAll(Hive.close);

  setUp(() {
    service = _Service();
    manager = LnReaderManager(
      service: service,
      fetch: (_, _) async => throw StateError('nothing here runs a plugin'),
    );
    active = ActiveSourceCubit();
    langs = _Langs();
    sl
      ..registerSingleton<LnReaderExtensionService>(service)
      ..registerSingleton<LnReaderManager>(manager)
      ..registerSingleton<NovelLangPrefs>(langs);
  });
  tearDown(() async {
    await active.close();
    await sl.reset();
  });

  Future<void> pump(WidgetTester tester, {bool repo = true}) async {
    final box = Hive.box<String>(kLnReaderReposBoxName);
    await box.clear();
    if (repo) await box.add(_repo);
    await tester.pumpWidget(
      MaterialApp(
        home: BlocProvider.value(
          value: active,
          child: const LnReaderSourcesScreen(),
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
    expect(find.text('No sources installed yet.'), findsOneWidget);
    await tap(tester, find.text('Repositories'));
    expect(find.textContaining('No novel repos added yet'), findsOneWidget);
    service.catalog = [_meta('Alpha')];
    await tap(tester, find.text('Add novel repo'));
    await tester.enterText(find.byType(TextField).last, _repo);
    await tap(tester, find.widgetWithText(FilledButton, 'Add'));
    expect(find.text('alice/novels'), findsOneWidget);
    expect(find.text('0 of 1 installed'), findsOneWidget);
  });

  testWidgets('installs from a repo, makes it active and removes it', (
    tester,
  ) async {
    service.catalog = [_meta('Alpha')];
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    await tap(tester, find.text('alice/novels'));
    expect(find.text('English • v1.0.9'), findsOneWidget);
    await tap(tester, find.text('Install'));
    expect(service.stored.keys, ['alpha']);
    expect(find.text('Installed'), findsWidgets);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tap(tester, find.text('Installed'));
    await tap(tester, find.text('Alpha'));
    expect(active.state, 'lnr:alpha');

    await tap(tester, find.byTooltip('More').first);
    expect(find.text('Source settings'), findsNothing);
    await tap(tester, find.text('Uninstall'));
    await tap(tester, find.text('Uninstall').last);
    expect(service.stored, isEmpty);
    expect(find.text('No sources installed yet.'), findsOneWidget);
  });

  testWidgets('starts with English and Multi, and names others in English', (
    tester,
  ) async {
    service.catalog = [
      _meta('Alpha'),
      _meta('Beta', lang: 'Русский'),
      _meta('Gamma', lang: 'Multi'),
      _meta('Delta', lang: '\u200eالعربية'),
    ];
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    await tap(tester, find.text('alice/novels'));
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Multi-language • v1.0.9'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);

    await tap(tester, find.byTooltip('Languages').last);
    expect(find.textContaining('Arabic'), findsOneWidget);
    await tap(tester, find.textContaining('Russian'));
    // The list's own spelling: that is what earlier versions saved.
    expect(langs.langs, {'English', 'Русский'});
    await tester.tapAt(const Offset(200, 20));
    await tester.pumpAndSettle();
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('a repo without English shows everything it has', (tester) async {
    service.catalog = [_meta('Beta', lang: 'Русский')];
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    await tap(tester, find.text('alice/novels'));
    expect(find.text('Beta'), findsOneWidget);
  });

  testWidgets('compares versions as numbers and updates', (tester) async {
    service.stored['alpha'] = _meta('Alpha');
    service.stored['beta'] = _meta('Beta', version: '2.0.0');
    service.catalog = [
      _meta('Alpha', version: '1.0.10'),
      _meta('Beta', version: '1.9.9'),
    ];
    await pump(tester);
    await tap(tester, find.text('Updates'));
    expect(find.textContaining('v1.0.9 → v1.0.10'), findsOneWidget);
    expect(find.text('Beta'), findsNothing);
    await tap(tester, find.text('Update'));
    expect(service.stored['alpha']!.version, '1.0.10');
    expect(find.textContaining('v1.0.9 →'), findsNothing);
  });

  testWidgets('a repo that cannot be reached says so', (tester) async {
    service.catalog = null;
    await pump(tester);
    await tap(tester, find.text('Repositories'));
    expect(find.text('Failed to load'), findsOneWidget);
  });
}
