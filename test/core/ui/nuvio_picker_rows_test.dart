import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/nuvio/nuvio_manager.dart';
import 'package:watch_app/core/nuvio/nuvio_models.dart';
import 'package:watch_app/core/playback/title_prefs.dart';
import 'package:watch_app/core/provider/provider_manager.dart';
import 'package:watch_app/core/repository/catalogue_repository.dart';
import 'package:watch_app/core/repository/source_repository.dart';
import 'package:watch_app/core/ui/source_switcher.dart';
import 'package:watch_app/core/zmode/match_store.dart';
import 'package:watch_app/core/zmode/source_matcher.dart';
import 'package:watch_app/core/zmode/zmode_ids.dart';
import 'package:watch_app/core/zmode/zmode_source_prefs.dart';
import 'package:watch_app/features/detail/cubit/detail_cubit.dart';
import 'package:watch_app/features/detail/wrong_title_sheet.dart';

import '../../support/picker_deps.dart';

const extra = (id: 'nuvio', label: 'Nuvio Plugins', repo: null, icon: null);
const film = ZCanonical(ZKind.movie, 'tmdb:42');
const plugin = NuvioScraper(
  uid: 'p1',
  repoUrl: 'https://r.test/m.json',
  id: 'p1',
  name: 'Plugin One',
  version: '1',
  filename: 'p1.js',
  supportedTypes: ['movie'],
  enabled: true,
  manifestEnabled: true,
  hasSettings: false,
);
final pluginId = nuvioScraperSourceId('p1');

class _Manager extends NuvioManager {
  _Manager() : super(dio: Dio());

  @override
  bool get hasEnabledScrapers => true;

  @override
  List<NuvioRepo> get repos => const [
    NuvioRepo(
      manifestUrl: 'https://r.test/m.json',
      name: 'Repo',
      lastUpdatedMs: 0,
    ),
  ];

  @override
  List<NuvioScraper> get scrapers => const [plugin];

  @override
  bool hasTarget(String sourceId) => true;
}

class _Sources implements SourceRepository {
  @override
  bool hasSource(String id) => id == extra.id || id == pluginId;

  @override
  List<({String id, String name})> get pickableSources => [
    (id: extra.id, name: extra.label),
  ];

  @override
  String displayName(String id) => id == pluginId ? plugin.name : extra.label;

  @override
  String baseUrlFor(String id) => '';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Details implements CatalogueRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _TitlePrefs extends TitlePrefsStore {
  @override
  String? category(String sourceId, String url) => null;
}

class _DetailCubit extends DetailCubit {
  _DetailCubit()
    : super(
        repo: _Details(),
        url: ZmodeIds.showUrl(film),
        prefs: _TitlePrefs(),
      );

  @override
  Future<void> refresh({bool dropCache = true}) async {}
}

Finder sheet(Finder child) =>
    find.descendant(of: find.byType(BottomSheet), matching: child);

void main() {
  late Directory directory;
  late MatchStore store;
  late SourceMatcher matcher;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('nuvio_picker_');
    Hive.init(directory.path);
    await registerPickerDeps(
      aniyomi: [aniSource(id: 7, name: 'Existing source')],
    );
    store = await MatchStore.open();
    final prefs = await ZSourcePrefs.open();
    final sources = _Sources();
    matcher = SourceMatcher(
      sources: sources,
      store: store,
      prefs: prefs,
      candidates: (_) => [],
    );
    sl.registerSingleton<NuvioManager>(_Manager());
    sl.registerSingleton<ProviderManager>(ProviderManager(dio: Dio()));
    sl.registerSingleton<SourceRepository>(sources);
    sl.registerSingleton<MatchStore>(store);
    sl.registerSingleton<SourceMatcher>(matcher);
  });

  tearDown(() async {
    await disposePickerDeps();
    await sl.reset();
    await Hive.close();
    await directory.delete(recursive: true);
  });

  testWidgets('default picker shows existing ids and extra row stays local', (
    tester,
  ) async {
    final before = categorizedSources().anime.map((s) => s.id).toList();
    expect(before, ['ani:7']);
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) {
              final switcher = SourceSwitcher(currentId: '', onChanged: (_) {});
              return Column(
                children: [
                  TextButton(
                    onPressed: () => switcher.showPicker(
                      context,
                      onPick: (id) => picked = id,
                    ),
                    child: const Text('Default'),
                  ),
                  TextButton(
                    onPressed: () => switcher.showPicker(
                      context,
                      onPick: (id) => picked = id,
                      extraMovieRows: const [extra],
                    ),
                    child: const Text('Extra'),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Default'));
    await tester.pumpAndSettle();
    expect(sheet(find.text(extra.label)), findsNothing);
    await tester.tap(sheet(find.textContaining('Existing source')));
    await tester.pumpAndSettle();
    expect(picked, 'ani:7');

    await tester.tap(find.text('Extra'));
    await tester.pumpAndSettle();
    // The row, plus the Nuvio tab that carries the same name.
    expect(sheet(find.text(extra.label)), findsNWidgets(2));
    expect(sheet(find.text('BETA')), findsNothing);
    await tester.tap(sheet(find.text(extra.label)).last);
    await tester.pumpAndSettle();
    expect(picked, extra.id);
    expect(categorizedSources().anime.map((s) => s.id), before);
    expect(
      categorizedSources().movies.map((s) => s.id),
      isNot(contains(extra.id)),
    );
  });

  testWidgets('title source label follows the pin and Auto Resolve clears it', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<DetailCubit>(
            create: (_) => _DetailCubit(),
            child: const MatchLine(canonical: film, title: 'Film'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Auto Resolve'));
    await tester.pumpAndSettle();
    // Only individual plugins are listed, not a run-all or repo row.
    // The one "Nuvio Plugins" text left is the tab title.
    expect(sheet(find.text(extra.label)), findsOneWidget);
    // "Repo" appears once: the small tag under the plugin, not its own row.
    expect(sheet(find.text('Repo')), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(sheet(find.text(plugin.name)));
      await Hive.box<Map>(MatchStore.boxName).flush();
    });
    await tester.pumpAndSettle();
    expect(matcher.pinnedSource(film), pluginId);
    expect(find.text(plugin.name), findsOneWidget);

    await tester.tap(find.text(plugin.name));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(sheet(find.text('Auto Resolve')));
      await Hive.box<Map>(MatchStore.boxName).flush();
    });
    await tester.pumpAndSettle();
    expect(matcher.pinnedSource(film), isNull);
    expect(find.text('Auto Resolve'), findsOneWidget);
  });

  test('Nuvio rows get their own tab, not the Zangetsu one', () {
    const own = (id: 'js1', label: 'Own', repo: null, icon: null);
    final tabs = ecosystemTabs([own, extra]);
    expect(tabs.map((t) => t.title), ['Zangetsu', 'Nuvio Plugins']);
    expect(tabs.first.rows, [own]);
    expect(tabs.last.rows, [extra]);
  });
}
