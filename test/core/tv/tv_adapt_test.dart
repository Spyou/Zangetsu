import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/theme/app_theme.dart';
import 'package:watch_app/core/theme/theme_controller.dart';
import 'package:watch_app/core/tv/tv_adapt.dart';
import 'package:watch_app/core/tv/tv_text_field.dart';
import 'package:watch_app/features/onboarding/how_it_works.dart';
import 'package:watch_app/features/settings/appearance_screen.dart';
import 'package:watch_app/l10n/app_localizations.dart';

const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;

void main() {
  late Directory dir;
  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('tv_adapt');
    Hive.init(dir.path);
    await Hive.openBox(ThemeController.boxName);
  });
  tearDownAll(() async {
    await Hive.close();
    dir.deleteSync(recursive: true);
  });
  tearDown(() => sl.reset());

  void mode({required bool tv}) =>
      sl.registerSingleton<AppMode>(AppMode(isTv: tv));

  Future<void> pump(WidgetTester t, Widget home) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        // The test font is wider than the real one; shrink it so cards fit.
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(0.6)),
          child: child!,
        ),
        home: home,
      ),
    );
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  bool focusIn(Finder finder) {
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused == null) return false;
    final targets = finder.evaluate().toSet();
    var found = targets.contains(focused);
    focused.visitAncestorElements((e) {
      found = found || targets.contains(e);
      return !found;
    });
    return found;
  }

  test('the phone gets back the very same widgets', () {
    for (final tv in [false, null]) {
      if (tv != null) mode(tv: tv);
      const field = TextField();
      final card = GestureDetector(onTap: () {});
      final row = InkWell(onTap: () {});
      expect(tvTextField(field), same(field));
      expect(tvTapTarget(card, label: 'x'), same(card));
      expect(tvInkWell(row), same(row));
    }
  });

  for (final lines in [1, 3]) {
    testWidgets('the arrows leave a $lines-line box, also after typing', (
      t,
    ) async {
      mode(tv: true);
      final above = FocusNode(), below = FocusNode();
      addTearDown(above.dispose);
      addTearDown(below.dispose);
      await pump(
        t,
        Scaffold(
          body: Column(
            children: [
              TextButton(
                focusNode: above,
                onPressed: () {},
                child: const Text('a'),
              ),
              tvTextField(TextField(maxLines: lines, autofocus: true)),
              TextButton(
                focusNode: below,
                onPressed: () {},
                child: const Text('b'),
              ),
            ],
          ),
        ),
      );
      expect(focusIn(find.byType(TvTextField)), isTrue);
      expect(t.testTextInput.isVisible, isFalse);
      await press(t, _down);
      expect(below.hasFocus, isTrue);
      await press(t, _up);
      await press(t, LogicalKeyboardKey.select);
      await t.enterText(find.byType(TextField), 'abc');
      await press(t, _up);
      expect(above.hasFocus, isTrue);
    });
  }

  testWidgets('holding OK runs the long press of a row', (t) async {
    mode(tv: true);
    var taps = 0, holds = 0;
    await pump(
      t,
      Scaffold(
        body: tvInkWell(
          InkWell(
            onTap: () => taps++,
            onLongPress: () => holds++,
            child: const Text('row'),
          ),
        ),
      ),
    );
    await press(t, _down);
    await press(t, LogicalKeyboardKey.select);
    expect((taps, holds), (1, 0));
    await t.sendKeyDownEvent(LogicalKeyboardKey.select);
    await t.pump(const Duration(seconds: 1));
    await t.sendKeyUpEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect((taps, holds), (1, 1));
  });

  testWidgets('How it works scrolls, then reaches its button', (t) async {
    mode(tv: true);
    await pump(t, const HowItWorksScreen());
    final position = t
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    expect(position.maxScrollExtent, greaterThan(0));
    for (var i = 0; i < 10; i++) {
      await press(t, _down);
    }
    expect(position.pixels, position.maxScrollExtent);
    expect(focusIn(find.byType(OutlinedButton)), isTrue);
    for (var i = 0; i < 10; i++) {
      await press(t, _up);
    }
    expect(position.pixels, 0);
  });

  testWidgets('accent cards and the colour sliders work by remote', (t) async {
    mode(tv: true);
    await pump(t, const AppearanceScreen());
    final custom = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_CustomCard',
    );
    final accents = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_AccentCard',
    );
    for (var i = 0; i < 3 && !focusIn(accents); i++) {
      await press(t, _down);
    }
    for (var i = 0; i < 12 && !focusIn(custom); i++) {
      await press(t, LogicalKeyboardKey.arrowRight);
    }
    expect(focusIn(custom), isTrue);

    await press(t, LogicalKeyboardKey.select);
    expect(find.byType(ColorPicker), findsNothing);
    final sliders = find.byType(Slider);
    expect(sliders, findsNWidgets(3));
    for (var i = 0; i < 4 && !focusIn(sliders.first); i++) {
      await press(t, _down);
    }
    expect(focusIn(sliders.first), isTrue);
    final before = t.widget<Slider>(sliders.first).value;
    await press(t, LogicalKeyboardKey.arrowRight);
    final after = t.widget<Slider>(sliders.first).value;
    expect(after, isNot(before));
    for (var i = 0; i < 3; i++) {
      await press(t, _down);
    }
    expect(t.widget<Slider>(sliders.first).value, after);
    expect(focusIn(sliders), isFalse);
  });

  testWidgets('the phone keeps its colour wheel', (t) async {
    mode(tv: false);
    await pump(t, const AppearanceScreen());
    final custom = find.byWidgetPredicate(
      (w) => w.runtimeType.toString() == '_CustomCard',
      skipOffstage: false,
    );
    await t.ensureVisible(custom);
    await t.pumpAndSettle();
    await t.tap(custom);
    await t.pumpAndSettle();
    expect(find.byType(ColorPicker), findsOneWidget);
  });

  testWidgets('a focused button gets a white outline on TV only', (t) async {
    for (final tv in [true, false]) {
      mode(tv: tv);
      final theme = buildAppTheme();
      expect(theme.filledButtonTheme.style == null, !tv);
      await pump(
        t,
        Theme(
          key: ValueKey(tv),
          data: theme,
          child: FilledButton(
            autofocus: true,
            onPressed: () {},
            child: const Text('Save'),
          ),
        ),
      );
      final shape = t
          .widget<Material>(
            find.descendant(
              of: find.byType(FilledButton),
              matching: find.byType(Material),
            ),
          )
          .shape;
      expect((shape! as OutlinedBorder).side.color == Colors.white, tv);
      await sl.reset();
    }
  });
}
