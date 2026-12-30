import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/tv/tv_settings_panel.dart';
import 'package:watch_app/core/tv/tv_text_field.dart';
import 'package:watch_app/core/tv/tv_alert_dialog.dart';
import 'package:watch_app/core/stremio/stremio_manager.dart';
import 'package:watch_app/core/stremio/stremio_sync.dart';
import 'package:watch_app/features/sources/stremio_sources_screen.dart';
import 'package:watch_app/features/sources/tv_source_widgets.dart';
import 'package:zangetsu_source_bridge/stremio.dart';

class _FakeSync extends ChangeNotifier implements StremioSync {
  @override
  String? lastError = 'Sync needs a retry';
  @override
  Future<void> refresh({Duration maxAge = Duration.zero}) async {
    lastError = null;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSecrets implements StremioSecretStore {
  @override
  Future<void> delete(String key) async {}

  @override
  Future<String?> read(String key) async => null;

  @override
  Future<void> write(String key, String value) async {}
}

StremioInstallation _installation({
  String id = 'stremio_1',
  bool streamOnly = false,
  bool enabled = true,
  int revision = 0,
}) {
  return StremioInstallation(
    id: id,
    name: streamOnly ? 'Streams Only' : 'Test Addon',
    version: '1.0.0',
    manifestId: 'org.test.addon',
    types: const ['movie'],
    idPrefixes: streamOnly ? const ['tt'] : const [],
    resources: streamOnly
        ? const [StremioResourceDescriptor(name: 'stream')]
        : const [
            StremioResourceDescriptor(name: 'catalog'),
            StremioResourceDescriptor(name: 'meta'),
            StremioResourceDescriptor(name: 'stream'),
            StremioResourceDescriptor(name: 'subtitles'),
          ],
    catalogs: streamOnly
        ? const []
        : const [StremioCatalog(type: 'movie', id: 'top', name: 'Top')],
    enabled: enabled,
    revision: revision,
    createdAt: 1,
    urlDigest: 'digest',
  );
}

class _FakeManager extends StremioManager {
  _FakeManager()
    : super(
        client: StremioClient(
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        ),
        secrets: _FakeSecrets(),
      );

  final List<StremioInstallation> _items = [];
  final moves = <(String, int)>[];
  Completer<void>? moveGate;

  @override
  Future<void> move(String id, int delta) async {
    moves.add((id, delta));
    await moveGate?.future;
    final index = _items.indexWhere((item) => item.id == id);
    final item = _items.removeAt(index);
    _items.insert(index + delta, item);
    notifyListeners();
  }

  @override
  List<StremioInstallation> get installations =>
      List<StremioInstallation>.unmodifiable(_items);

  @override
  StremioInstallation? byId(String id) {
    for (final item in _items) {
      if (item.id == id) return item;
    }
    return null;
  }

  @override
  Future<StremioInstallation> install(String rawUrl) async {
    if (rawUrl.contains('bad')) {
      throw const StremioInstallException('Addon request failed');
    }
    if (_items.any((i) => i.name == 'Test Addon')) {
      throw const StremioInstallException('addon is already installed');
    }
    final item = _installation(streamOnly: rawUrl.contains('streams'));
    _items.add(item);
    notifyListeners();
    return item;
  }

  @override
  Future<void> setEnabled(String id, bool enabled) async {
    final index = _items.indexWhere((i) => i.id == id);
    _items[index] = _items[index].copyWith(
      enabled: enabled,
      revision: _items[index].revision + 1,
    );
    notifyListeners();
  }

  @override
  Future<StremioInstallation> configure(String id, String rawUrl) async {
    final index = _items.indexWhere((i) => i.id == id);
    _items[index] = _items[index].copyWith(
      revision: _items[index].revision + 1,
    );
    notifyListeners();
    return _items[index];
  }

  @override
  Future<void> setCatalogVisible(
    String id,
    String type,
    String catalogId,
    bool visible,
  ) async {
    final index = _items.indexWhere((item) => item.id == id);
    _items[index] = _items[index].copyWith(
      hiddenCatalogs: visible
          ? []
          : [
              jsonEncode([type, catalogId]),
            ],
    );
    notifyListeners();
  }

  @override
  Future<void> remove(String id) async {
    _items.removeWhere((i) => i.id == id);
    notifyListeners();
  }

  @override
  Future<Uri?> baseUri(String id) async => Uri.parse('https://addon.example');
}

void main() {
  late _FakeManager manager;

  setUp(() {
    manager = _FakeManager();
    sl.registerSingleton<StremioManager>(manager);
  });

  tearDown(() => sl.reset());

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(const MaterialApp(home: StremioSourcesScreen()));
    await tester.pump();
  }

  Future<void> pumpTv(WidgetTester tester) async {
    sl.registerSingleton<AppMode>(const AppMode(isTv: true));
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pump(tester);
    await tester.pumpAndSettle();
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    if (key == LogicalKeyboardKey.select) {
      // A row ignores a second OK within 250 ms of real time.
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 260)),
      );
    }
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  const up = LogicalKeyboardKey.arrowUp;
  const down = LogicalKeyboardKey.arrowDown;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  const ok = LogicalKeyboardKey.select;

  T? above<T extends Widget>() => FocusManager.instance.primaryFocus?.context
      ?.findAncestorWidgetOfExactType<T>();
  String? focusedRow() => above<TvSettingsRow>()?.title;
  String? focusedButton() => above<TvSourceButton>()?.semanticLabel;

  Future<void> moveTo(WidgetTester tester, String name) async {
    for (var i = 0; i < 20 && focusedRow() != name; i++) {
      await press(tester, down);
    }
    expect(focusedRow(), name);
  }

  testWidgets('a pending addon sync is visible and can be retried', (
    tester,
  ) async {
    final sync = _FakeSync();
    sl.registerSingleton<StremioSync>(sync);
    addTearDown(sync.dispose);
    await tester.pumpWidget(const MaterialApp(home: StremioSourcesScreen()));
    await tester.pump();
    expect(find.text('Addon sync pending'), findsOneWidget);
    await tester.tap(find.text('Retry sync'));
    await tester.pump();
    expect(find.text('Addon sync pending'), findsNothing);
  });

  testWidgets('TV: the remote walks the menu, the list and a page of it', (
    tester,
  ) async {
    manager._items.add(_installation());
    await pumpTv(tester);
    expect(focusedRow(), 'Addons');
    await press(tester, right);
    expect(focusedRow(), 'Test Addon');
    await press(tester, right);
    expect(focusedButton(), 'Test Addon, settings');
    await press(tester, ok);
    expect(find.text('Update URL'), findsOneWidget);
    // Back: page, then list, then menu, and only then out of the screen.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focusedButton(), 'Test Addon, settings');
    await press(tester, left);
    expect(focusedRow(), 'Test Addon');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focusedRow(), 'Addons');
    expect(find.byType(StremioSourcesScreen), findsOneWidget);
  });

  testWidgets('TV: moving over the menu filters the addons', (tester) async {
    manager._items.add(_installation(streamOnly: true));
    await pumpTv(tester);
    expect(find.text('Streams Only'), findsOneWidget);
    await press(tester, down);
    expect(focusedRow(), 'Catalogues');
    expect(find.text('Streams Only'), findsNothing);
    // Nothing in there to go to.
    await press(tester, right);
    expect(focusedRow(), 'Catalogues');
    await moveTo(tester, 'Streams');
    expect(find.text('Streams Only'), findsOneWidget);
    await press(tester, up);
    expect(focusedRow(), 'Metadata');
  });

  testWidgets('TV: adds an addon by its link', (tester) async {
    await pumpTv(tester);
    expect(tester.testTextInput.isVisible, isFalse);
    await moveTo(tester, 'Add Addon');
    await press(tester, ok);
    final field = tester.widget<TvTextField>(find.byType(TvTextField));
    field.controller!.text = 'https://addon.example/manifest.json';
    await tester.tap(find.text('Install Addon'));
    await tester.pumpAndSettle();
    expect(manager.installations, hasLength(1));
    expect(find.byType(TvAlertDialog), findsNothing);
    expect(find.text('Test Addon'), findsOneWidget);
    expect(focusedRow(), 'Add Addon');
  });

  testWidgets('TV: reorders an addon and keeps the cursor', (tester) async {
    manager._items.addAll([
      _installation(id: 'first'),
      _installation(id: 'second'),
    ]);
    await pumpTv(tester);
    await press(tester, right);
    await press(tester, right);
    await press(tester, ok);
    await moveTo(tester, 'Move down');
    await press(tester, ok);
    expect(manager.installations.map((i) => i.id), ['second', 'first']);
    expect(focusedRow(), 'Move down');
    await press(tester, ok); // already last
    expect(manager.moves, [('first', 1)]);
    await press(tester, up);
    await press(tester, ok);
    expect(manager.moves, [('first', 1), ('first', -1)]);
  });

  testWidgets('TV: turns an addon and its Home rows off', (tester) async {
    manager._items.add(_installation());
    await pumpTv(tester);
    await press(tester, right);
    await press(tester, ok);
    expect(manager.installations.single.enabled, isFalse);
    expect(focusedRow(), 'Test Addon');
    expect(find.text('OK to turn it on. Right for more'), findsOneWidget);
    await press(tester, right);
    await press(tester, ok);
    await moveTo(tester, 'Top · Movies');
    await press(tester, ok);
    expect(
      manager.installations.single.isCatalogVisible('movie', 'top'),
      isFalse,
    );
    expect(manager.installations.single.enabled, isFalse);
  });

  testWidgets('TV: changes the link of an addon', (tester) async {
    manager._items.add(_installation());
    await pumpTv(tester);
    await press(tester, right);
    await press(tester, right);
    await press(tester, ok);
    await moveTo(tester, 'Update URL');
    await press(tester, ok);
    final field = tester.widget<TvTextField>(
      find.descendant(
        of: find.byType(TvAlertDialog),
        matching: find.byType(TvTextField),
      ),
    );
    field.controller!.text = 'https://updated.example/manifest.json';
    await press(tester, right);
    await press(tester, ok);
    expect(manager.installations.single.revision, 1);
    expect(find.byType(TvAlertDialog), findsNothing);
    expect(focusedRow(), 'Update URL');
  });

  testWidgets('TV: removing asks first, starting on Cancel', (tester) async {
    manager._items.add(_installation());
    await pumpTv(tester);
    await press(tester, right);
    await press(tester, right);
    await press(tester, right);
    expect(focusedButton(), 'Test Addon, remove');
    await press(tester, ok);
    expect(manager.installations, hasLength(1));
    expect(FocusManager.instance.primaryFocus!.debugLabel, 'tv-alert-Cancel');
    await press(tester, right);
    await press(tester, ok);
    expect(manager.installations, isEmpty);
    // The row is gone; Left still gets back to the menu.
    await press(tester, left);
    expect(focusedRow(), 'Addons');
  });

  Future<void> addUrl(WidgetTester tester, String url) async {
    await tester.ensureVisible(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), url);
    await tester.pump();
    await tester.ensureVisible(find.text('Install Addon'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Install Addon'));
    tester.testTextInput.hide();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pumpAndSettle();
  }

  testWidgets('shows overview and disables install for an empty URL', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Stremio Addons'), findsOneWidget);
    expect(find.text('Overview'), findsOneWidget);
    expect(find.text('Installed Addons'), findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Install Addon'),
          )
          .onPressed,
      isNull,
    );
    await tester.enterText(find.byType(TextField), '   ');
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Install Addon'),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('rounded text-only tabs preserve addon filtering', (
    tester,
  ) async {
    manager._items.add(_installation(streamOnly: true));
    await pump(tester);
    final allTab = tester.widget<ChoiceChip>(
      find.widgetWithText(ChoiceChip, 'All'),
    );
    expect(allTab.showCheckmark, isFalse);
    expect(allTab.shape, isA<StadiumBorder>());
    expect(allTab.selected, isTrue);

    final catalogues = find.widgetWithText(ChoiceChip, 'Catalogues');
    await tester.ensureVisible(catalogues);
    await tester.pumpAndSettle();
    await tester.tap(catalogues);
    await tester.pumpAndSettle();
    expect(find.text('Streams Only'), findsNothing);
    expect(tester.widget<ChoiceChip>(catalogues).selected, isTrue);
    expect(manager.installations, hasLength(1));

    final streams = find.widgetWithText(ChoiceChip, 'Streams');
    await tester.ensureVisible(streams);
    await tester.pumpAndSettle();
    await tester.tap(streams);
    await tester.pumpAndSettle();
    expect(find.text('Streams Only'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(streams).selected, isTrue);
  });

  testWidgets('cards and actions fit a narrow phone with larger text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    manager._items.add(_installation());
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(1.3)),
          child: child!,
        ),
        home: const StremioSourcesScreen(),
      ),
    );
    await tester.ensureVisible(find.byTooltip('Remove'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Version 1.0.0'), findsOneWidget);
    await tester.tap(find.byTooltip('Update URL'));
    await tester.pumpAndSettle();
    expect(find.text('Update Test Addon'), findsOneWidget);
  });

  testWidgets('installs, enables, configures and removes an addon', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('No addons yet. Add an addon to get started.'), findsOne);

    await addUrl(tester, 'https://addon.example/manifest.json');
    expect(find.text('Test Addon'), findsOne);
    expect(find.text('1 catalogue · streams · metadata · subtitles'), findsOne);
    final installation = manager.installations.single;

    await tester.ensureVisible(find.byType(Switch));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch));
    await tester.pump(const Duration(milliseconds: 300));
    expect(manager.byId(installation.id)!.enabled, isFalse);

    await tester.ensureVisible(find.byTooltip('Update URL'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Update URL'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(find.byType(TextField).last, 'https://b.example');
    await tester.tap(find.text('Save'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(manager.byId(installation.id)!.revision, 2);

    await tester.ensureVisible(find.byTooltip('Remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Remove'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(manager.installations, isEmpty);
    expect(find.text('Test Addon'), findsNothing);
  });

  testWidgets('Home rows can be hidden without disabling the addon', (
    tester,
  ) async {
    await pump(tester);
    await addUrl(tester, 'https://addon.example');
    await tester.ensureVisible(find.text('Home rows'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Home rows'));
    await tester.pumpAndSettle();
    expect(find.textContaining(RegExp(r'^1 of 1 on')), findsOne);
    final row = find.widgetWithText(SwitchListTile, 'Top');
    expect(find.descendant(of: row, matching: find.text('Movies')), findsOne);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(
      manager.installations.single.isCatalogVisible('movie', 'top'),
      isFalse,
    );
    expect(find.textContaining(RegExp(r'^0 of 1 on')), findsOne);
    expect(manager.installations.single.enabled, isTrue);
  });

  testWidgets('repeat add is rejected without a second row', (tester) async {
    await pump(tester);
    await addUrl(tester, 'https://addon.example/manifest.json');
    await tester.pump(const Duration(seconds: 5));
    await addUrl(tester, 'https://addon.example/manifest.json');

    expect(manager.installations, hasLength(1));
    expect(find.text('addon is already installed'), findsOne);
    expect(find.text('Test Addon'), findsOne);
  });

  testWidgets('a failed manifest shows an error and adds nothing', (
    tester,
  ) async {
    await pump(tester);
    await addUrl(tester, 'https://bad.example/manifest.json');

    expect(manager.installations, isEmpty);
    expect(find.text('Addon request failed'), findsOne);
  });

  testWidgets('stream-only addon explains it needs a catalogue addon', (
    tester,
  ) async {
    await pump(tester);
    await addUrl(tester, 'https://addon.example/streams');

    expect(find.text('Streams Only'), findsOne);
    expect(find.textContaining('add a catalogue addon to browse'), findsOne);
  });
}
