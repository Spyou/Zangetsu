import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';

import 'package:watch_app/features/settings/poster_card_settings_screen.dart';
import 'package:watch_app/core/poster_source/custom_poster_prefs.dart';
import 'package:watch_app/l10n/l10n.dart';

void main() {
  setUp(() {
    CustomPosterPrefs.resetMemoryForTest();
  });

  tearDown(() async {
    await GetIt.I.reset();
  });

  Widget buildApp() => const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: SingleChildScrollView(child: CustomPosterSourceSection()),
        ),
      );

  testWidgets('shows master toggle and URL field',
      (WidgetTester tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    expect(find.text('Use custom posters'), findsOneWidget);
    expect(find.text('URL pattern'), findsOneWidget);
  });

  testWidgets('URL pattern field accepts valid URL',
      (WidgetTester tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    await tester.enterText(
      find.byType(TextField),
      'https://example.com/{imdb_id}.jpg',
    );
    await tester.pump();

    expect(find.widgetWithText(FilledButton, 'Save'), findsOneWidget);
  });

  testWidgets('shows error for invalid URL', (WidgetTester tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'not-a-url');
    await tester.pump();

    expect(find.textContaining('http:// or https://'), findsOneWidget);
  });

  testWidgets('save persists the pattern', (WidgetTester tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    await tester.enterText(
      find.byType(TextField),
      'https://example.com/{imdb_id}.jpg',
    );
    await tester.pump();

    final saveButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save'),
    );
    saveButton.onPressed!();
    await tester.pump();

    expect(CustomPosterPrefs.pattern, 'https://example.com/{imdb_id}.jpg');
  });

  testWidgets('clear removes the pattern', (WidgetTester tester) async {
    CustomPosterPrefs.setPattern('https://example.com/{imdb_id}.jpg');
    await tester.pumpWidget(buildApp());
    await tester.pump();

    final clearButton = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Clear'),
    );
    clearButton.onPressed!();
    await tester.pump();

    expect(CustomPosterPrefs.pattern, '');
  });

  testWidgets('hide labels toggle updates prefs', (WidgetTester tester) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    expect(find.text('Hide labels on custom posters'), findsOneWidget);

    // Master toggle, hide-labels toggle, then the surface toggles.
    final switches = find.byType(Switch);
    final hideLabelsSwitch = tester.widget<Switch>(switches.at(1));
    hideLabelsSwitch.onChanged!(false);
    await tester.pump();

    expect(CustomPosterPrefs.hideLabelsOnCustom, isFalse);
  });

  testWidgets('save is disabled until the URL is valid', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(buildApp());
    await tester.pump();

    await tester.enterText(find.byType(TextField), 'not-a-url');
    await tester.pump();

    final save = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save'),
    );
    expect(save.onPressed, isNull);

    await tester.enterText(
      find.byType(TextField),
      'https://example.com/{imdb_id}.jpg',
    );
    await tester.pump();

    final validSave = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Save'),
    );
    expect(validSave.onPressed, isNotNull);
  });

  testWidgets('surface toggles update prefs', (WidgetTester tester) async {
    CustomPosterPrefs.setPattern('https://example.com/{imdb_id}.jpg');
    await tester.pumpWidget(buildApp());
    await tester.pump();

    expect(find.text('Home rows'), findsOneWidget);

    // Call onChanged directly to avoid hit-testing off-screen toggles.
    // Index 0 = master, 1 = hide-labels, 2 = Home rows.
    final switches = find.byType(Switch);
    final homeSwitch = tester.widget<Switch>(switches.at(2));
    homeSwitch.onChanged!(false);
    await tester.pump();

    expect(
      CustomPosterPrefs.isSurfaceEnabled(CustomPosterSurface.home),
      isFalse,
    );
  });
}
