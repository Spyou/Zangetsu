import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/mode/content_mode.dart';
import 'package:watch_app/core/ui/nav_prefs.dart';
import 'package:watch_app/core/zmode/zmode_prefs.dart';
import 'package:watch_app/features/shell/pill_dock.dart';

void main() {
  late DockTab active;
  late bool collapsed;
  late bool open;
  late StateSetter update;
  (ContentMode, StreamKind)? picked;
  var longPresses = 0;

  Future<void> pump(
    WidgetTester tester, {
    double width = 360,
    double textScale = 1,
    TextDirection direction = TextDirection.ltr,
    List<DockTab> tabs = NavPrefs.defaultTabs,
    bool modes = true,
    bool haptics = true,
  }) async {
    active = tabs.first;
    collapsed = false;
    open = false;
    picked = null;
    longPresses = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: Directionality(textDirection: direction, child: child!),
        ),
        home: StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return Scaffold(
              extendBody: true,
              // As in the shell, where a column gives the bar its own height.
              bottomNavigationBar: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PillDock(
                    tabs: tabs,
                    active: active,
                    collapsed: collapsed,
                    iconBuilder: (tab, {required selected, required color}) =>
                        Icon(Icons.circle, color: color),
                    onSelected: (tab) => setState(() => active = tab),
                    onProfileLongPress: () => longPresses++,
                    mode: modes ? (ContentMode.anime, StreamKind.anime) : null,
                    modesOpen: open,
                    haptics: haptics,
                    onModeButton: () => setState(() => open = !open),
                    onModeSelected: (mode, kind) => setState(() {
                      picked = (mode, kind);
                      open = false;
                    }),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  final bar = find.byKey(const ValueKey('pillDock'));
  Finder cells() => find.descendant(of: bar, matching: find.byType(InkWell));
  double labelOpacity(WidgetTester tester, String label) => tester
      .widget<Opacity>(
        find
            .ancestor(of: find.text(label), matching: find.byType(Opacity))
            .first,
      )
      .opacity;

  testWidgets('only the open tab shows its name, and the bar keeps its width', (
    tester,
  ) async {
    await pump(tester);
    final width = tester.getSize(bar).width;
    expect(labelOpacity(tester, 'Home'), 1);
    expect(labelOpacity(tester, 'Sources'), 0);

    await tester.tap(find.bySemanticsLabel('Sources'));
    // Halfway through the slide nothing may overflow.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();

    expect(active, DockTab.sources);
    expect(labelOpacity(tester, 'Home'), 0);
    expect(labelOpacity(tester, 'Sources'), 1);
    expect(tester.getSize(bar).width, width);
  });

  testWidgets('shrinks on scroll without moving the page inset', (
    tester,
  ) async {
    await pump(tester);
    final before = tester.getSize(bar);
    final slot = tester.getSize(find.byType(PillDock)).height;
    update(() => collapsed = true);
    await tester.pumpAndSettle();

    expect(tester.getSize(bar).width, lessThan(before.width));
    expect(tester.getSize(find.byType(PillDock)).height, slot);
    expect(labelOpacity(tester, 'Home'), 0);
  });

  testWidgets('shrinking and growing on scroll moves as one piece', (
    tester,
  ) async {
    await pump(tester);
    for (final tab in ['Home', 'Sources']) {
      await tester.tap(find.bySemanticsLabel(tab));
      await tester.pumpAndSettle();
      for (final shut in [true, false]) {
        update(() => collapsed = shut);
        await tester.pump();
        var widest = tester.getRect(bar).width;
        var narrowest = widest;
        for (var i = 0; i < 30; i++) {
          await tester.pump(const Duration(milliseconds: 16));
          final rect = tester.getRect(bar);
          final left =
              tester.getRect(find.bySemanticsLabel('Home')).left - rect.left;
          final right =
              rect.right -
              tester.getRect(find.bySemanticsLabel('Profile')).right;
          // The tabs fill the bar exactly on every frame, at both ends.
          expect(
            left,
            closeTo(6, 0.6),
            reason: '$tab shut=$shut frame $i left',
          );
          expect(
            right,
            closeTo(6, 0.6),
            reason: '$tab shut=$shut frame $i right',
          );
          widest = math.max(widest, rect.width);
          narrowest = math.min(narrowest, rect.width);
        }
        await tester.pumpAndSettle();
        // It springs a little past and back, but only a little.
        final after = tester.getRect(bar).width;
        final past = shut ? after - narrowest : widest - after;
        expect(past, inInclusiveRange(1, 10), reason: '$tab shut=$shut bounce');
      }
    }
  });

  testWidgets('the bar grows with the modes and the tabs stay put', (
    tester,
  ) async {
    await pump(tester);
    final button = find.byKey(const ValueKey('pillMode'));
    final barRect = tester.getRect(bar);
    final buttonRect = tester.getRect(button);
    final slot = tester.getSize(find.byType(PillDock));
    // Closed, the modes are cut off by the bar and take no taps.
    await tester.tap(find.text('Manga'), warnIfMissed: false);
    expect(picked, isNull);

    await tester.tap(button);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.takeException(), isNull);
    expect(tester.getRect(button), buttonRect);
    await tester.pumpAndSettle();
    expect(tester.getRect(bar).bottom, barRect.bottom);
    expect(tester.getRect(bar).width, barRect.width);
    expect(tester.getRect(bar).height, greaterThan(barRect.height));
    expect(tester.getSize(find.byType(PillDock)), slot);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    expect(find.bySemanticsLabel('Sources'), findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(open, isFalse);
    expect(picked, isNull);
    expect(tester.getRect(bar), barRect);
  });

  testWidgets('every mode can be picked, with three tabs too', (tester) async {
    for (final tabs in [
      NavPrefs.defaultTabs,
      const [DockTab.home, DockTab.sources, DockTab.profile],
    ]) {
      for (final (name, mode, kind) in [
        ('Anime', ContentMode.anime, StreamKind.anime),
        ('Movie/TV', ContentMode.anime, StreamKind.movie),
        ('Manga', ContentMode.manga, null),
        ('Novel', ContentMode.novel, null),
      ]) {
        await pump(tester, tabs: tabs);
        await tester.tap(find.byKey(const ValueKey('pillMode')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        expect(picked?.$1, mode, reason: name);
        if (kind != null) expect(picked?.$2, kind, reason: name);
      }
    }
  });

  for (final direction in TextDirection.values) {
    testWidgets(
      'sliding along the bar opens the tab let go on (${direction.name})',
      (tester) async {
        await pump(tester, direction: direction);
        final width = tester.getSize(bar).width;
        final forward = direction == TextDirection.ltr ? 1.0 : -1.0;
        final from = tester.getCenter(find.bySemanticsLabel('Home'));
        final gesture = await tester.startGesture(from);
        // Slowly to the far end, over the mode button on the way.
        for (var i = 0; i < 20; i++) {
          await gesture.moveBy(Offset(forward * width / 20, 0));
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(tester.takeException(), isNull);
        expect(active, DockTab.home, reason: 'only changes on letting go');
        // Finger still down, holding on the last tab.
        await tester.pumpAndSettle();
        expect(labelOpacity(tester, 'Profile'), 1);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(active, DockTab.profile);
        expect(open, isFalse);
        expect(longPresses, 0);
      },
    );
  }

  testWidgets('letting go over the mode button lands on a tab', (tester) async {
    await pump(tester);
    final button = tester.getCenter(find.byKey(const ValueKey('pillMode')));
    final gesture = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel('Profile')),
    );
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    await gesture.moveTo(Offset(tester.getCenter(bar).dx + 4, button.dy));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(open, isFalse);
    expect(active, DockTab.sources);
  });

  testWidgets('a tapped tab splashes inside the pill, on the way too', (
    tester,
  ) async {
    await pump(tester);
    final splash = find.byKey(const ValueKey('pillSplash'));
    expect(splash, isNot(paints..circle()));
    // Another tab, then the one already open.
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.bySemanticsLabel('Sources'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        splash,
        paints
          ..clipRRect()
          ..circle(),
      );
      await tester.pumpAndSettle();
      expect(splash, isNot(paints..circle()));
    }
  });

  testWidgets('the modes give touch feedback', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('pillMode')));
    await tester.pumpAndSettle();
    for (final name in ['Anime', 'Novel']) {
      final target = find.bySemanticsLabel(name);
      final press = await tester.startGesture(tester.getCenter(target));
      await tester.pump(const Duration(milliseconds: 200));
      final ink = find.descendant(of: target, matching: find.byType(Material));
      expect(
        Material.of(
          tester.element(
            find.descendant(of: ink, matching: find.byType(InkWell)),
          ),
        ),
        paints..circle(),
        reason: name,
      );
      await press.cancel();
      await tester.pumpAndSettle();
    }
    expect(picked, isNull);
  });

  testWidgets('opening the modes never changes the page inset', (tester) async {
    await pump(tester);
    final slot = tester.getSize(find.byType(PillDock)).height;
    await tester.tap(find.byKey(const ValueKey('pillMode')));
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getSize(find.byType(PillDock)).height, slot);
    }
  });

  testWidgets('vibrates on taps, and not at all when turned off', (
    tester,
  ) async {
    var buzzes = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') buzzes++;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    for (final on in [true, false]) {
      await pump(tester, haptics: on);
      buzzes = 0;
      await tester.tap(find.bySemanticsLabel('Sources'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('pillMode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manga'));
      await tester.pumpAndSettle();
      expect(buzzes, on ? 3 : 0, reason: 'taps, haptics $on');
      buzzes = 0;
      await tester.timedDrag(
        find.bySemanticsLabel('Home'),
        const Offset(200, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();
      expect(buzzes, on ? greaterThan(0) : 0, reason: 'slide, haptics $on');
    }
  });

  testWidgets('a keyboard reaches the modes only while they are open', (
    tester,
  ) async {
    await pump(tester);
    bool modeFocused() {
      final focused = FocusManager.instance.primaryFocus?.context;
      return focused != null &&
          find
              .descendant(
                of: find.byElementPredicate((e) => e == focused),
                matching: find.text('Manga'),
              )
              .evaluate()
              .isNotEmpty;
    }

    Future<bool> tabReachesManga() async {
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        if (modeFocused()) return true;
      }
      return false;
    }

    expect(await tabReachesManga(), isFalse);
    await tester.tap(find.byKey(const ValueKey('pillMode')));
    await tester.pumpAndSettle();
    expect(await tabReachesManga(), isTrue);
  });

  testWidgets('long-press on Profile reaches the switcher', (tester) async {
    await pump(tester);
    await tester.longPress(find.bySemanticsLabel('Profile'));
    expect(longPresses, 1);
  });

  testWidgets('runs right to left', (tester) async {
    await pump(tester, direction: TextDirection.rtl);
    expect(
      tester.getCenter(find.bySemanticsLabel('Home')).dx,
      greaterThan(tester.getCenter(find.bySemanticsLabel('Profile')).dx),
    );
  });

  for (final (width, scale) in [(320.0, 1.0), (360.0, 2.0), (800.0, 1.0)]) {
    testWidgets('fits and stays tappable at $width wide, text x$scale', (
      tester,
    ) async {
      await pump(
        tester,
        width: width,
        textScale: scale,
        tabs: const [
          DockTab.home,
          DockTab.downloads,
          DockTab.history,
          DockTab.profile,
        ],
      );
      for (final (shut, picker) in [
        (false, false),
        (true, false),
        (false, true),
      ]) {
        update(() {
          collapsed = shut;
          open = picker;
        });
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final rect = tester.getRect(bar);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(width));
        for (final cell in cells().evaluate()) {
          final size = cell.size!;
          expect(size.width, greaterThanOrEqualTo(47.9));
          expect(size.height, greaterThanOrEqualTo(47.9));
        }
      }
    });
  }

  testWidgets('drops the mode button when there are no modes', (tester) async {
    await pump(tester, modes: false);
    expect(find.byKey(const ValueKey('pillMode')), findsNothing);
    expect(cells(), findsNWidgets(NavPrefs.defaultTabs.length));
  });
}
