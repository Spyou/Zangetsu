import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/mihon/mihon_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/nuvio/nuvio_provider.dart';
import 'package:watch_app/core/nuvio/nuvio_runtime.dart';
import 'package:watch_app/features/sources/nuvio_sources_screen.dart';
import 'package:watch_app/features/sources/tv_source_widgets.dart';
import 'package:watch_app/features/sources/providers_hub_screen.dart';

import '../../support/picker_deps.dart';

const repoUrl = 'https://repo.test/manifest.json';

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());

  @override
  List<NuvioRepo> repos = [];

  @override
  bool globalEnabled = true;

  bool enabled = true;
  String? repoError;
  bool? globalSet;
  bool? groupSet;
  bool? stremioSet;
  int? concurrencySet;
  (String, bool)? toggle;
  String? removed;

  @override
  List<NuvioScraper> get scrapers => [
    if (repos.isNotEmpty)
      NuvioScraper(
        uid: 'sample',
        repoUrl: repoUrl,
        id: 'sample',
        name: 'Sample scraper',
        version: '1.2.3',
        filename: 'sample.js',
        supportedTypes: const ['movie'],
        enabled: enabled,
        manifestEnabled: true,
        hasSettings: true,
        description: 'Finds sample films',
        languages: const ['en', 'hin', 'hi'],
      ),
  ];

  @override
  Future<void> setGlobalEnabled(bool v) async {
    globalSet = globalEnabled = v;
    notifyListeners();
  }

  @override
  Future<void> setGroupByRepo(bool v) async {
    groupSet = v;
    notifyListeners();
  }

  @override
  Future<void> refresh(String manifestUrl) async {
    repos = [
      NuvioRepo(
        manifestUrl: repoUrl,
        name: 'Sample repository',
        lastUpdatedMs: 0,
        error: repoError,
      ),
    ];
    notifyListeners();
  }

  @override
  Future<void> setEnableInStremioMode(bool v) async {
    stremioSet = v;
    notifyListeners();
  }

  @override
  Future<void> setMaxConcurrentPlugins(int n) async {
    concurrencySet = n;
    notifyListeners();
  }

  @override
  Future<NuvioRepo> addRepo(String rawUrl) async {
    if (rawUrl != 'repo.test') {
      throw const NuvioManifestException('Invalid test URL');
    }
    final repo = NuvioRepo(
      manifestUrl: repoUrl,
      name: 'Sample repository',
      version: '4.5',
      description: 'A test repo',
      lastUpdatedMs: DateTime.now().millisecondsSinceEpoch,
    );
    repos = [repo];
    notifyListeners();
    return repo;
  }

  @override
  Future<void> setScraperEnabled(String uid, bool v) async {
    toggle = (uid, v);
    enabled = v;
    notifyListeners();
  }

  @override
  Future<void> removeRepo(String manifestUrl) async {
    removed = manifestUrl;
    repos = [];
    notifyListeners();
  }

  @override
  Future<String?> scriptOf(String uid) async => '// Test fixture';

  @override
  Future<void> recordSettingsLayout(
    String uid,
    List<Map<String, dynamic>> fields,
  ) async {}

  @override
  Map<String, dynamic> settingsOf(String uid) => {'password': 'secret-value'};
}

class _Runtime extends NuvioRuntime {
  _Runtime() : super(fetch: (_) async => throw StateError('Unexpected fetch'));

  @override
  Future<List<Map<String, dynamic>>> settingsLayout({
    required String code,
    required String scraperUid,
    Map<String, dynamic> settings = const {},
  }) async => [
    {'type': 'password', 'key': 'password', 'label': 'Password'},
  ];
}

class _Provider extends Fake implements NuvioProvider {}

void main() {
  late _Manager manager;
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('nuvio_sources_');
    Hive.init(dir.path);
    await registerPickerDeps();
    sl.registerSingleton<MihonManager>(MihonManager());
    manager = _Manager();
    sl.registerSingleton<NuvioManager>(manager);
    sl.registerSingleton<NuvioRuntime>(_Runtime());
  });

  tearDown(() async {
    await disposePickerDeps();
    await sl.reset();
    await Hive.close();
    await dir.delete(recursive: true);
  });

  Future<void> open(WidgetTester tester) {
    // Tall enough that the whole screen is built; no scrolling in the tests.
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    return tester.pumpWidget(const MaterialApp(home: NuvioSourcesScreen()));
  }

  Future<void> add(WidgetTester tester, String url) async {
    await tester.tap(find.byKey(const Key('nuvio_add_repo_btn')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('nuvio_add_repo_input')), url);
    await tester.tap(find.byKey(const Key('nuvio_add_repo_submit')));
    await tester.pumpAndSettle();
  }

  Future<void> tapKey(WidgetTester tester, Key key) async {
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
  }

  Future<void> expand(WidgetTester tester) =>
      tapKey(tester, Key('nuvio_expand_$repoUrl'));

  testWidgets('shows the empty state, then adds a repo and its scrapers', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('No Nuvio repositories added yet.'), findsOneWidget);
    await add(tester, 'repo.test');
    expect(find.text('Sample repository'), findsOneWidget);
    await expand(tester);
    expect(find.text('Sample scraper'), findsOneWidget);
  });

  testWidgets('shows a repo error in a banner without adding a row', (
    tester,
  ) async {
    await open(tester);
    await add(tester, 'bad URL');
    expect(find.byKey(const Key('nuvio_error_banner')), findsOneWidget);
    expect(find.textContaining('Invalid test URL'), findsOneWidget);
    expect(manager.repos, isEmpty);
  });

  testWidgets('toggles a scraper and confirms removal', (tester) async {
    await manager.addRepo('repo.test');
    await open(tester);
    await expand(tester);
    await tapKey(tester, const Key('nuvio_switch_sample'));
    expect(manager.toggle, ('sample', false));

    await tapKey(tester, const Key('nuvio_repo_menu'));
    await tester.tap(find.text('Remove repo'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(manager.removed, isNull);
    await tester.tap(find.byKey(const Key('nuvio_confirm_remove_btn')));
    await tester.pumpAndSettle();
    expect(manager.removed, repoUrl);
    expect(find.text('Sample scraper'), findsNothing);
    expect(find.text('No Nuvio repositories added yet.'), findsOneWidget);
  });

  testWidgets('a repo and its plugins still show everything they did', (
    tester,
  ) async {
    sl.registerSingleton<NuvioProvider>(_Provider());
    await manager.addRepo('repo.test');
    await open(tester);
    expect(find.text('1 of 1 on'), findsNWidgets(2));
    await expand(tester);
    // "hin" and "hi" are one language.
    expect(find.text('English +1 • Movie'), findsOneWidget);

    await tapKey(tester, const Key('nuvio_menu_sample'));
    expect(find.text('v1.2.3 • Movie'), findsOneWidget);
    expect(find.text('Finds sample films\n\nEnglish, Hindi'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    await tester.tap(find.text('Test'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('nuvio-tester-id')), findsOneWidget);
    expect(find.text('Sample scraper').hitTestable(), findsOneWidget);
    await tester.tap(find.byKey(const Key('nuvio_tester_type_tv')));
    await tester.pumpAndSettle();
    expect(find.text('Season'), findsOneWidget);
    expect(find.text('Episode'), findsOneWidget);
    Navigator.of(tester.element(find.text('Season'))).pop();
    await tester.pumpAndSettle();

    await tapKey(tester, const Key('nuvio_repo_menu'));
    expect(find.text('v4.5 • repo.test'), findsOneWidget);
    expect(find.text('A test repo\n\n$repoUrl'), findsOneWidget);
    expect(find.text('Copy link'), findsOneWidget);
    manager.repoError = 'Could not download: Other';
    await tester.tap(find.text('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('Could not download: Other'), findsOneWidget);
    expect(find.textContaining('Refresh failed'), findsOneWidget);
  });

  testWidgets('search finds plugins on both pages', (tester) async {
    await manager.addRepo('repo.test');
    await open(tester);
    await tester.enterText(find.byType(TextField), 'samp');
    await tester.pumpAndSettle();
    expect(find.text('Sample scraper'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'nothing');
    await tester.pumpAndSettle();
    expect(find.text('No results'), findsOneWidget);
  });

  testWidgets('turned off, the list says so and can turn it back on', (
    tester,
  ) async {
    await manager.addRepo('repo.test');
    manager.globalEnabled = false;
    await open(tester);
    await tapKey(tester, const Key('nuvio_global_switch'));
    expect(manager.globalSet, isTrue);
    expect(find.byKey(const Key('nuvio_global_switch')), findsNothing);
  });

  testWidgets('TV has the plugins, repositories and settings', (tester) async {
    await sl.unregister<AppMode>();
    sl.registerSingleton<AppMode>(const AppMode(isTv: true));
    await manager.addRepo('repo.test');
    await open(tester);
    for (final key in ['settings', 'test', 'switch']) {
      expect(find.byKey(Key('nuvio_${key}_sample')), findsOneWidget);
    }
    await tapKey(tester, const Key('nuvio_switch_sample'));
    expect(manager.toggle, ('sample', false));

    // Done on the keyboard goes to what the search found.
    await tester.enterText(find.byType(TextField), 'samp');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<TvSourceGroup>(),
      isNotNull,
    );
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Repositories'));
    await tester.pumpAndSettle();
    expect(find.byKey(Key('nuvio_refresh_$repoUrl')), findsOneWidget);
    await tapKey(tester, Key('nuvio_remove_$repoUrl'));
    expect(manager.removed, isNull); // asks first
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Plugin settings'));
    await tester.pumpAndSettle();
    await tapKey(tester, const Key('nuvio_group_by_repo_switch'));
    expect(manager.groupSet, isTrue);
    await tapKey(tester, const Key('nuvio_stremio_mode_switch'));
    expect(manager.stremioSet, isTrue);
    await tapKey(tester, const Key('nuvio_global_switch'));
    expect(manager.globalSet, isFalse);
    await tapKey(tester, const Key('nuvio_concurrency_value'));
    await tester.tap(find.text('5'));
    await tester.pumpAndSettle();
    expect(manager.concurrencySet, 5);
  });

  testWidgets('the settings reach the manager', (tester) async {
    await open(tester);
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tapKey(tester, const Key('nuvio_group_by_repo_switch'));
    expect(manager.groupSet, isTrue);
    await tapKey(tester, const Key('nuvio_global_switch'));
    expect(manager.globalSet, isFalse);
    expect(manager.enableInStremioMode, isFalse);
    await tester.ensureVisible(
      find.byKey(const Key('nuvio_stremio_mode_switch')),
    );
    await tester.tap(find.byKey(const Key('nuvio_stremio_mode_switch')));
    await tester.pumpAndSettle();
    expect(manager.stremioSet, isTrue);
    await tester.ensureVisible(
      find.byKey(const Key('nuvio_concurrency_inc_btn')),
    );
    await tester.tap(find.byKey(const Key('nuvio_concurrency_inc_btn')));
    await tester.pumpAndSettle();
    expect(manager.concurrencySet, 4);
  });

  testWidgets('password settings obscure the saved value', (tester) async {
    await manager.addRepo('repo.test');
    await open(tester);
    await expand(tester);
    await tapKey(tester, const Key('nuvio_menu_sample'));
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    final password = tester.widget<EditableText>(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(EditableText),
      ),
    );
    expect(password.obscureText, isTrue);
    expect(password.controller.text, 'secret-value');
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Text && widget.data == 'secret-value' ||
            widget is RichText && widget.text.toPlainText() == 'secret-value',
      ),
      findsNothing,
    );
  });

  testWidgets('hub opens Nuvio management', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ProvidersHubScreen()));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Nuvio Plugins'));
    await tester.tap(find.text('Nuvio Plugins'));
    await tester.pumpAndSettle();
    expect(find.byType(NuvioSourcesScreen), findsOneWidget);
  });
}
