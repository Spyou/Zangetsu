import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:watch_app/core/app_mode.dart';
import 'package:watch_app/core/di/injector.dart';
import 'package:watch_app/core/tv/tv_focusable.dart';
import 'package:watch_app/core/ui/media_info_sheet.dart';

void main() {
  testWidgets('holding OK opens the menu and Remove can be picked', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 2;
    addTearDown(t.view.reset);
    sl.registerSingleton<AppMode>(AppMode(isTv: true));
    addTearDown(sl.reset);
    var tapped = 0, played = 0, removed = 0;
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TvFocusable(
              autofocus: true,
              onTap: () => tapped++,
              onLongPress: () => showMediaInfoSheet(
                context,
                title: 'Show',
                detail: Future.value(),
                inMyList: false,
                onPlay: () => played++,
                onOpenDetail: () {},
                onToggleMyList: () async => false,
                onRemoveFromContinue: () => removed++,
              ),
              child: const SizedBox(width: 200, height: 100),
            ),
          ),
        ),
      ),
    );
    await t.pump();

    // A remote keeps repeating the key for as long as it is held.
    Future<void> hold(LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(key);
      for (var i = 0; i < 24; i++) {
        await t.pump(const Duration(milliseconds: 50));
        if (i >= 8) await t.sendKeyRepeatEvent(key);
      }
      await t.sendKeyUpEvent(key);
      await t.pump(const Duration(milliseconds: 500));
    }

    await hold(LogicalKeyboardKey.select);
    expect(find.text('Remove'), findsOneWidget);
    expect(played, 0);

    for (final key in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await t.sendKeyEvent(key);
      await t.pump(const Duration(milliseconds: 300));
    }
    // Held a little long on Remove too: the card underneath must not open.
    await hold(LogicalKeyboardKey.select);
    expect(find.text('Remove'), findsNothing);
    expect((tapped, played, removed), (0, 0, 1));
  });
}
