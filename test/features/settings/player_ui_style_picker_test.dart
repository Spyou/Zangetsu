import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/playback/playback_prefs.dart';
import 'package:watch_app/features/settings/player_ui_style_picker.dart';
import 'package:watch_app/l10n/app_localizations_en.dart';

void main() {
  testWidgets('renders both previews and persists the selected style', (tester) async {
    final directory = (await tester.runAsync(() async {
      final temp = await Directory.systemTemp.createTemp('player-ui-style');
      Hive.init(temp.path);
      await PlaybackPrefs.init();
      return temp;
    }))!;
    addTearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });
    final prefs = PlaybackPrefs();
    final l10n = AppLocalizationsEn();

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: StatefulBuilder(builder: (context, setState) {
          return PlayerUiStylePicker(
            title: l10n.playerUiStyle,
            currentStyle: prefs.playerUiStyle,
            classicLabel: l10n.playerUiClassic,
            glassLabel: l10n.playerUiGlassDock,
            onChanged: (value) async {
              await prefs.setPlayerUiStyle(value);
              setState(() {});
            },
          );
        }),
      ),
    ));

    final classic = find.byKey(const ValueKey('player-ui-style-classic'));
    final nuvio = find.byKey(const ValueKey('player-ui-style-glass_dock'));
    expect(find.text('Classic'), findsOneWidget);
    expect(find.text('Nuvio Larp'), findsOneWidget);
    expect(tester.getCenter(classic).dy, tester.getCenter(nuvio).dy);

    await tester.runAsync(() async {
      await tester.tap(nuvio);
      await Hive.box(PlaybackPrefs.boxName).flush();
    });
    await tester.pumpAndSettle();
    expect(prefs.playerUiStyle, 'glass_dock');
    await tester.runAsync(() async {
      await tester.tap(classic);
      await Hive.box(PlaybackPrefs.boxName).flush();
    });
    await tester.pumpAndSettle();
    expect(prefs.playerUiStyle, 'classic');
  });
}
