import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/models/media_item.dart';
import 'package:watch_app/core/models/provider_info.dart';
import 'package:watch_app/core/playback/search_prefs.dart';
import 'package:watch_app/features/home/tv_search_input_screen.dart';

/// Lets real time pass beyond [TvFocusable]'s 250 ms wall-clock guard, so
/// the next press of the same key counts as a new press. That guard reads
/// `DateTime.now()`, which a widget test's fake clock does not advance.
Future<void> waitOutPressGuard(WidgetTester tester) => tester.runAsync(
  () => Future<void>.delayed(const Duration(milliseconds: 300)),
);

void main() {
  test(
    'TV keyboard preference survives reopening the settings store',
    () async {
      final dir = await Directory.systemTemp.createTemp('tv-keyboard-prefs-');
      Hive.init(dir.path);
      await SearchPrefs.init();
      final prefs = SearchPrefs();
      // New is the default for a fresh install.
      expect(prefs.tvSearchStyle, 'new');
      // An explicit opt-out from the earlier test build stays Classic.
      await Hive.box(SearchPrefs.boxName).put('youtubeTvKeyboard', false);
      expect(prefs.tvSearchStyle, 'classic');
      await Hive.box(SearchPrefs.boxName).put('youtubeTvKeyboard', true);
      expect(prefs.tvSearchStyle, 'new');
      await prefs.setTvSearchStyle('new');
      await Hive.close();
      await SearchPrefs.init();
      expect(SearchPrefs().tvSearchStyle, 'new');
      await SearchPrefs().setTvSearchStyle('classic');
      await Hive.close();
      await SearchPrefs.init();
      expect(SearchPrefs().tvSearchStyle, 'classic');
      await Hive.close();
      await dir.delete(recursive: true);
    },
  );

  testWidgets(
    'one-row alphabetical keyboard switches to symbols and retains input',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: TvSearchInputScreen(
            initialQuery: '',
            compactStyle: true,
            inlineSearch: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // a to z in order on a single row, not a QWERTY grid.
      final a = tester.getRect(find.byKey(const ValueKey('tv-key-a')));
      final b = tester.getRect(find.byKey(const ValueKey('tv-key-b')));
      final q = tester.getRect(find.byKey(const ValueKey('tv-key-q')));
      final z = tester.getRect(find.byKey(const ValueKey('tv-key-z')));
      expect(b.left, greaterThan(a.left));
      expect(q.left, greaterThan(b.left));
      expect(z.left, greaterThan(q.left));
      expect(z.center.dy, closeTo(a.center.dy, 0.01));
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
        'A',
      );
      await tester.tap(find.byKey(const ValueKey('tv-key-symbols')));
      await tester.pump();
      expect(find.byKey(const ValueKey('tv-key-a')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('tv-key-1')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
        'A1',
      );
      // abc brings the letters back; after the first letter they are lower
      // case.
      await waitOutPressGuard(tester);
      await tester.tap(find.byKey(const ValueKey('tv-key-symbols')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tv-key-b')));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('tv-key-space')));
      await tester.pump();
      expect(
        tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
        'A1b ',
      );
      expect(tester.testTextInput.isVisible, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.byKey(const ValueKey('tv-search-back-hint')), findsNothing);
    },
  );

  testWidgets('New capitalizes only the first letter, again once emptied', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: TvSearchInputScreen(
          initialQuery: '',
          compactStyle: true,
          inlineSearch: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final key in ['s', 'o', 'l']) {
      await tester.tap(find.byKey(ValueKey('tv-key-$key')));
      await tester.pumpAndSettle();
    }
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
      'Sol',
    );
    // The one-row keyboard has no Clear key: backspace down to empty.
    for (var i = 0; i < 3; i++) {
      await waitOutPressGuard(tester);
      await tester.tap(find.byKey(const ValueKey('tv-key-delete')));
      await tester.pumpAndSettle();
    }
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
      'Search',
    );
    for (final key in ['t', 'a', 'n']) {
      await tester.tap(find.byKey(ValueKey('tv-key-$key')));
      await tester.pumpAndSettle();
    }
    expect(
      tester.widget<Text>(find.byKey(const ValueKey('tv-search-draft'))).data,
      'Tan',
    );
  });

  testWidgets('render TV keyboard preview without overflow', (tester) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      final loader = FontLoader('PreviewSans')
        ..addFont(rootBundle.load('assets/fonts/Inter.ttf'));
      await loader.load();
      final icons = FontLoader('MaterialIcons')
        ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    });
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: ThemeData.dark().copyWith(
            textTheme: ThemeData.dark().textTheme.apply(
              fontFamily: 'PreviewSans',
            ),
          ),
          home: TvSearchInputScreen(
            initialQuery: 'SOL',
            loadRecommendations: (_) async => const [
              MediaItem(
                id: 'solo',
                title: 'Solo Leveling',
                url: '/solo',
                type: ProviderType.anime,
                sourceId: 'metadata',
              ),
              MediaItem(
                id: 'solanin',
                title: 'Solanin',
                url: '/solanin',
                type: ProviderType.anime,
                sourceId: 'metadata',
              ),
              MediaItem(
                id: 'sol2',
                title: 'Solo Leveling Season 2',
                url: '/solo2',
                type: ProviderType.anime,
                sourceId: 'metadata',
              ),
            ],
            compactStyle: true,
            recentQueries: [
              'Solo Leveling',
              'One Piece',
              'Attack on Titan',
              'Demon Slayer',
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      expect(data, isNotNull);
      image.dispose();
    });
  });
  testWidgets('one-row keyboard fits on one line on a 960dp TV', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      const MaterialApp(
        home: TvSearchInputScreen(
          initialQuery: '',
          compactStyle: true,
          inlineSearch: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    final paragraph = tester.renderObject<RenderParagraph>(find.text('123'));
    expect(
      paragraph.getBoxesForSelection(
        const TextSelection(baseOffset: 0, extentOffset: 3),
      ),
      hasLength(1),
    );
    // 123, SPACE, every letter and backspace share one row inside the screen.
    final symbols = tester.getRect(
      find.byKey(const ValueKey('tv-key-symbols')),
    );
    final delete = tester.getRect(find.byKey(const ValueKey('tv-key-delete')));
    for (final key in ['space', 'a', 'm', 'z']) {
      final rect = tester.getRect(find.byKey(ValueKey('tv-key-$key')));
      expect(rect.center.dy, closeTo(symbols.center.dy, 0.01), reason: key);
    }
    expect(delete.center.dy, closeTo(symbols.center.dy, 0.01));
    expect(symbols.left, greaterThanOrEqualTo(0));
    expect(delete.right, lessThanOrEqualTo(960));
    expect(tester.takeException(), isNull);
  });
}
