import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:hive/hive.dart';
import 'package:watch_app/core/download/download_prefs.dart';
import 'package:watch_app/core/download/download_manager.dart';
import 'package:watch_app/features/settings/download_location_screen.dart';

class _DownloadManager extends Fake implements DownloadManager {
  @override
  Future<List<({String path, String label, bool removable})>>
  listDownloadVolumes() async => const [];
}

void main() {
  setUp(() async {
    // In memory: a widget test's fake clock never lets a disk write finish.
    await Hive.openBox(DownloadPrefs.boxName, bytes: Uint8List(0));
    GetIt.instance.registerSingleton<DownloadPrefs>(DownloadPrefs());
    GetIt.instance.registerSingleton<DownloadManager>(_DownloadManager());
  });

  tearDown(() async {
    await GetIt.instance.reset();
    await Hive.close();
  });

  testWidgets('one folder for everything, with a way back to the default',
      (tester) async {
    await DownloadPrefs().setLocation(
      'content://com.android.externalstorage.documents/tree/primary%3AMovies',
      'Internal storage › Movies',
    );
    await tester.pumpWidget(
      const MaterialApp(home: DownloadLocationScreen()),
    );
    await tester.pump();

    expect(find.text('Internal storage › Movies'), findsOneWidget);
    expect(find.text('Available drives'), findsNothing);
    await tester.tap(find.text('Reset to default'));
    await tester.pumpAndSettle();
    expect(find.text('Downloads › Zangetsu'), findsOneWidget);
    expect(find.text('Reset to default'), findsNothing);
  });

  testWidgets('the private switch does not hide where chapters go',
      (tester) async {
    await DownloadPrefs().setKeepPrivate(true);
    await tester.pumpWidget(
      const MaterialApp(home: DownloadLocationScreen()),
    );
    await tester.pump();

    expect(find.text('Downloads › Zangetsu'), findsOneWidget);
    expect(find.text('Manga and novels'), findsOneWidget);
  });

  testWidgets('shows the default folder and a way to change it',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: DownloadLocationScreen()),
    );
    await tester.pump();

    expect(find.text('Change'), findsOneWidget);
    expect(find.text('Downloads › Zangetsu'), findsOneWidget);
  });

  group('folderLabelFromUri', () {
    Uri tree(String docId) => Uri.parse(
        'content://com.android.externalstorage.documents/tree/$docId');

    test('internal storage folder', () {
      expect(folderLabelFromUri(tree('primary%3AMovies')),
          'Internal storage › Movies');
    });
    test('nested internal folder', () {
      expect(folderLabelFromUri(tree('primary%3AMovies%2FAnime')),
          'Internal storage › Movies › Anime');
    });
    test('SD card folder', () {
      expect(folderLabelFromUri(tree('1A2B-3C4D%3ADownloads')),
          'SD card › Downloads');
    });
    test('falls back to Folder when unparseable', () {
      expect(folderLabelFromUri(Uri.parse('content://x/tree/')), 'Folder');
    });
  });
}
