import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/mihon/mihon_extension_service.dart';
import 'package:watch_app/features/sources/mihon_repo_tab.dart';

/// Widget tests for the Mihon repo add/browse/install UI. Structural twin of
/// `test/aniyomi/aniyomi_repo_ui_test.dart` — deliberately duplicated per
/// spec Decision 3, not shared with the anime test.

/// Wraps [child] in a minimal MaterialApp+Scaffold suitable for widget tests.
Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: child),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  // Hive is initialised once for all tests in this file; boxes are cleared
  // between tests via box.clear(). This avoids repeated close+reinit cycles
  // which can hang on some macOS CI configurations.
  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('mihon_repo_ui_test_');
    Hive.init(tempDir.path);
    await Hive.openBox<String>(kMihonReposBoxName);
    await Hive.openBox<dynamic>(MihonExtensionService.installedBoxName);
  });

  tearDownAll(() async {
    await Hive.close();
    await tempDir.delete(recursive: true);
  });

  // Clear Hive box state between tests so each starts from a known baseline.
  setUp(() async {
    await Hive.box<String>(kMihonReposBoxName).clear();
    await Hive.box<dynamic>(MihonExtensionService.installedBoxName).clear();
  });

  // ── MihonAddRepoDialog ──────────────────────────────────────────────────

  group('MihonAddRepoDialog', () {
    testWidgets('typing a URL and tapping Add pops the dialog with that URL',
        (tester) async {
      String? result;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => ElevatedButton(
              onPressed: () async {
                result = await showDialog<String>(
                  context: ctx,
                  builder: (_) => const MihonAddRepoDialog(),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byType(TextField),
        'https://example.com/my-repo',
      );
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pumpAndSettle();

      expect(result, 'https://example.com/my-repo');
    });

    testWidgets('does not render a RECOMMENDED section', (tester) async {
      await tester.pumpWidget(_wrap(
        Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () => showDialog<String>(
              context: ctx,
              builder: (_) => const MihonAddRepoDialog(),
            ),
            child: const Text('Open'),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Add Mihon repo'), findsOneWidget);
      expect(find.text('RECOMMENDED'), findsNothing);
    });
  });
}
